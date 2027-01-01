import {randomUUID} from 'node:crypto';
import {supabaseAdmin} from '../../../lib/supabase/admin';
import {secretHash} from '../../../lib/customer-request-server';
import {requestCredentialsSchema,requestCustomerSchema,requestBodyLimit,requestImageLimit,type RequestAsset} from '../../../lib/customer-requests';
import {fileKind} from '../../../lib/business/files';

export const runtime='nodejs';
export const maxDuration=60;
const headers={'Cache-Control':'private, no-store','X-Robots-Tag':'noindex, nofollow'};
function reply(error:string,status=400) {return Response.json({error},{status,headers});}
function validRequest(request:Request,limit:number) {
  const size=Number(request.headers.get('content-length'));
  return request.headers.get('origin')===new URL(request.url).origin && Number.isFinite(size) && size>0 && size<=limit;
}
function clientAddress(request:Request) {
  const forwarded=request.headers.get('x-forwarded-for')?.split(',')[0]?.trim();
  return (forwarded || request.headers.get('x-real-ip') || 'unknown').slice(0,128);
}
async function allowRequest(request:Request,token:string,action:'verify'|'submit') {
  const {data,error}=await supabaseAdmin().rpc('check_customer_request_rate_limit',{
    ip_digest:secretHash(clientAddress(request)),
    token_digest:secretHash(token),
    action_name:action,
  });
  if(error) return reply('Service unavailable. Contact the dealership.',503);
  if(!data) return reply('Too many attempts. Wait a few minutes and try again.',429);
  return null;
}
export async function POST(request:Request) {
  if(!validRequest(request,2048)) return reply('Invalid request.',400);
  try {
    const input=requestCredentialsSchema.safeParse(await request.json());if(!input.success) return reply('Link or code unavailable.',403);
    const limited=await allowRequest(request,input.data.token,'verify');if(limited) return limited;
    const {data,error}=await supabaseAdmin().rpc('verify_customer_request',{token_digest:secretHash(input.data.token),code_digest:secretHash(`${input.data.token}:${input.data.code}`)});
    return error ? reply('Service unavailable. Contact the dealership.',503) : data ? Response.json({verified:true},{headers}) : reply('Link or code unavailable.',403);
  } catch {return reply('Service unavailable. Contact the dealership.',503);}
}
export async function PUT(request:Request) {
  if(!validRequest(request,requestBodyLimit)) return reply('Request too large or unavailable. Use images up to 2 MB each.',413);
  try {
    const form=await request.formData();const credentials=requestCredentialsSchema.safeParse({token:form.get('token'),code:form.get('code')});
    if(!credentials.success) return reply('Link or code unavailable.',403);
    const limited=await allowRequest(request,credentials.data.token,'submit');if(limited) return limited;
    const input=requestCustomerSchema.safeParse({full_name:form.get('full_name'),email:form.get('email'),phone:form.get('phone'),address:form.get('address'),archived:false});
    if(!input.success || form.get('confirm')!=='on') return reply(input.success ? 'Confirm your details before submitting.' : input.error.issues[0].message);
    const files:{id:string;side:string;bytes:Uint8Array;extension:string;mime:string}[]=[];
    for(const side of ['front','back']) {
      const file=form.get(side);if(!(file instanceof File) || !file.size) continue;
      if(file.size>requestImageLimit) return reply('Use images up to 2 MB per side.');
      const bytes=new Uint8Array(await file.arrayBuffer()),kind=fileKind(bytes);
      if(!kind) return reply('Unsupported image. Use JPG, PNG or WebP.');
      files.push({id:randomUUID(),side,bytes,...kind});
    }
    const db=supabaseAdmin();const claim=randomUUID();
    const begin=await db.rpc('begin_customer_request_submission',{token_digest:secretHash(credentials.data.token),code_digest:secretHash(`${credentials.data.token}:${credentials.data.code}`),submission:claim,details:input.data,file_list:files.map(({id,side,extension})=>({id,side,extension}))});
    if(begin.error) return reply('Service unavailable. Contact the dealership.',503);
    if(!begin.data) return reply('This request is closed, expired, locked or already being submitted. Contact the dealership.',409);
    const assets=begin.data as RequestAsset[];
    for(const asset of assets) {
      const file=files.find(item=>item.id===asset.id)!;
      const upload=await db.storage.from('customer-licences').upload(asset.path,file.bytes,{contentType:file.mime,upsert:false});
      if(upload.error) return reply('Image upload was interrupted. Contact the dealership for a replacement request.',503);
    }
    const result=await db.rpc('finish_customer_request_submission',{submission:claim});
    if(!result.error && result.data) return Response.json({submitted:true},{headers});
    // A lost response may have committed. Keep reserved objects for staff recovery;
    // never remove files that might now belong to an approved customer.
    return reply('Submission status could not be confirmed. Contact the dealership before trying again.',503);
  } catch {return reply('Unable to submit. Contact the dealership if you already pressed Submit.',503);}
}
