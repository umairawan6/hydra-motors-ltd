import {beforeEach,describe,expect,it,vi} from 'vitest';
import {createHash} from 'node:crypto';
const {rpc,upload}=vi.hoisted(()=>({rpc:vi.fn(),upload:vi.fn()}));
vi.mock('../lib/supabase/admin',()=>({supabaseAdmin:()=>({rpc,storage:{from:()=>({upload})}})}));
vi.mock('../lib/customer-request-server',()=>({secretHash:(value:string)=>createHash('sha256').update(value).digest('hex')}));
import {POST,PUT} from '../app/customer-details/api/route';
const token='a'.repeat(64),code='12345678',origin='http://localhost:3000';
function jsonRequest(extra:Record<string,string>={}) {
  return new Request(`${origin}/customer-details/api`,{method:'POST',headers:{origin,'content-type':'application/json','content-length':'100',...extra},body:JSON.stringify({token,code})});
}
function submission(file?:File) {
  const form=new FormData();for(const [key,value] of Object.entries({token,code,full_name:'Test Buyer',email:'test@example.test',phone:'',address:'1 Test Road AB1 2CD',confirm:'on'})) form.set(key,value);
  if(file) form.set('front',file);
  return new Request(`${origin}/customer-details/api`,{method:'PUT',headers:{origin,'content-length':'2000'},body:form});
}
function allowRateLimit() {
  rpc.mockImplementation(async(name:string,args?:{file_list?:{id:string;side:string}[]})=>{
    if(name==='check_customer_request_rate_limit') return {data:true,error:null};
    if(name==='begin_customer_request_submission') return {data:(args?.file_list ?? []).map(file=>({...file,path:`test/${file.id}.jpg`})),error:null};
    if(name==='finish_customer_request_submission') return {data:true,error:null};
    return {data:true,error:null};
  });
}
beforeEach(()=>{rpc.mockReset();upload.mockReset();});
describe('public customer request boundary',()=>{
  it('rejects cross-origin and over-limit requests before database calls',async()=>{
    expect((await POST(jsonRequest({origin:'https://another.example'}))).status).toBe(400);
    expect((await PUT(new Request(`${origin}/customer-details/api`,{method:'PUT',headers:{origin,'content-length':'9999999'},body:'x'}))).status).toBe(413);
    expect(rpc).not.toHaveBeenCalled();
  });
  it('returns only verification state and hashes credentials before database use',async()=>{
    allowRateLimit();
    const response=await POST(jsonRequest());
    expect(await response.json()).toEqual({verified:true});expect(response.headers.get('cache-control')).toContain('no-store');
    expect(rpc.mock.calls[0][0]).toBe('check_customer_request_rate_limit');
    expect(rpc.mock.calls[1][1]).toEqual({token_digest:createHash('sha256').update(token).digest('hex'),code_digest:createHash('sha256').update(`${token}:${code}`).digest('hex')});
  });
  it('returns the same unavailable response for invalid or closed credentials',async()=>{
    rpc.mockImplementation(async(name:string)=>name==='check_customer_request_rate_limit'?{data:true,error:null}:{data:false,error:null});
    const response=await POST(jsonRequest());
    expect(response.status).toBe(403);expect(await response.json()).toEqual({error:'Link or code unavailable.'});
  });
  it('rejects unsupported image contents before reserving an upload',async()=>{
    allowRateLimit();
    const response=await PUT(submission(new File(['<svg/>'],'image.jpg',{type:'image/jpeg'})));
    expect(response.status).toBe(400);expect(rpc.mock.calls.map(call=>call[0])).toEqual(['check_customer_request_rate_limit']);
  });
  it('submits optional-image-free details only after an atomic claim and finalization',async()=>{
    allowRateLimit();
    expect((await PUT(submission())).status).toBe(200);
    expect(rpc.mock.calls.map(call=>call[0])).toEqual(['check_customer_request_rate_limit','begin_customer_request_submission','finish_customer_request_submission']);expect(upload).not.toHaveBeenCalled();
  });
  it('keeps an interrupted image reservation for durable staff cleanup and does not finalize',async()=>{
    allowRateLimit();
    upload.mockResolvedValue({error:{message:'network failure'}});
    expect((await PUT(submission(new File([new Uint8Array([255,216,255,0])],'front.jpg',{type:'image/jpeg'})))).status).toBe(503);
    expect(rpc.mock.calls.map(call=>call[0])).toEqual(['check_customer_request_rate_limit','begin_customer_request_submission']);expect(upload).toHaveBeenCalledTimes(1);
  });
  it('returns 429 when the database rate limit rejects the attempt',async()=>{
    rpc.mockResolvedValue({data:false,error:null});
    const response=await POST(jsonRequest());
    expect(response.status).toBe(429);
    expect(rpc.mock.calls.map(call=>call[0])).toEqual(['check_customer_request_rate_limit']);
  });
});
