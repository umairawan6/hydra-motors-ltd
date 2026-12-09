import {beforeAll,afterAll,describe,it,expect} from 'vitest';
import {database,asStaff,staff} from './helpers/database';
import {canManageRequests,requestContactSchema,requestCustomerSchema} from '../lib/customer-requests';
import type {PGlite} from '@electric-sql/pglite';

let db:PGlite;
const token='a'.repeat(64),code='b'.repeat(64),wrong='c'.repeat(64);
const details={full_name:'Test Buyer',email:'buyer@example.test',phone:'',address:'1 Test Road, AB1 2CD'};
const claim='20000000-0000-4000-8000-000000000001';
async function create() {
  return asStaff(db,staff.admin,async()=>{
    const result=await db.query<{id:string}>('select public.create_customer_request($1,$2,$3,$4) as id',['buyer@example.test','email',token,code]);return result.rows[0].id;
  },true);
}
async function service<T>(work:()=>Promise<T>) {
  await db.exec('begin;set local role service_role');try {const result=await work();await db.exec('commit');return result;}catch(error){await db.exec('rollback');throw error;}
}
async function verify(value=code) {
  return service(async()=> (await db.query<{ok:boolean}>('select public.verify_customer_request($1,$2) as ok',[token,value])).rows[0].ok);
}
async function submit(files:unknown[]=[]) {
  return service(async()=> (await db.query<{assets:unknown}>('select public.begin_customer_request_submission($1,$2,$3,$4,$5) as assets',[token,code,claim,JSON.stringify(details),JSON.stringify(files)])).rows[0].assets);
}
beforeAll(async()=>{db=await database();},60000);
afterAll(async()=>{await db.close();});
// Each test uses fresh request rows; customer fixtures created by approval are
// explicitly cleaned through the owner connection in this isolated database.
import {beforeEach} from 'vitest';
beforeEach(async()=>{await db.exec("delete from public.customer_licence_images; delete from public.customer_detail_requests; delete from public.customers; delete from storage.objects where bucket_id='customer-licences'");});

describe('customer self-service requests',()=>{
  it('requires full customer and licence permissions; raw secrets and anonymous RPCs are inaccessible',async()=>{
    await create();
    for(const id of [staff.sales,staff.manager,staff.inactive]) {
      await expect(asStaff(db,id,()=>db.query('select public.create_customer_request($1,$2,$3,$4)',['buyer@example.test','email',wrong,wrong]))).rejects.toThrow('Access denied');
      expect(await asStaff(db,id,async()=> (await db.query('select id from public.customer_detail_requests')).rows)).toHaveLength(0);
    }
    await expect(asStaff(db,null,()=>db.query('select id from public.customer_detail_requests'))).rejects.toThrow();
    await expect(asStaff(db,staff.admin,()=>db.query('select token_hash from public.customer_detail_requests'))).rejects.toThrow();
    for(const id of [null,staff.admin]) await expect(asStaff(db,id,()=>db.query('select public.verify_customer_request($1,$2)',[token,code]))).rejects.toThrow();
  });
  it('locks after ten wrong codes, including attempts made through submission',async()=>{
    await create();
    for(let i=0;i<9;i++) expect(await verify(wrong)).toBe(false);
    await service(()=>db.query('select public.begin_customer_request_submission($1,$2,$3,$4,$5)',[token,wrong,claim,JSON.stringify(details),'[]']));
    expect(await verify()).toBe(false);
    expect((await db.query<{n:number}>('select failed_attempts n from public.customer_detail_requests')).rows[0].n).toBe(10);
  });
  it('rejects expired/replaced links and revives only a pending request with fresh secrets',async()=>{
    const id=await create();await db.exec("update public.customer_detail_requests set expires_at=now()-interval '1 second'");expect(await verify()).toBe(false);
    await asStaff(db,staff.admin,()=>db.query('select public.replace_customer_request($1,$2,$3)',[id,wrong,wrong]),true);
    expect(await verify()).toBe(false);
    expect(await service(async()=> (await db.query<{ok:boolean}>('select public.verify_customer_request($1,$2) ok',[wrong,wrong])).rows[0].ok)).toBe(true);
  });
  it('submits once, exposes no existing record and creates a customer only on idempotent staff approval',async()=>{
    const id=await create();expect(await submit()).toEqual([]);
    expect(await submit()).toBeNull();expect(await verify()).toBe(false);
    expect((await db.query('select id from public.customers')).rows).toHaveLength(0);
    await service(()=>db.query('select public.finish_customer_request_submission($1)',[claim]));
    await expect(asStaff(db,staff.sales,()=>db.query('select public.approve_customer_request($1)',[id]))).rejects.toThrow('Access denied');
    const approve=()=>asStaff(db,staff.admin,async()=> (await db.query<{id:string}>('select public.approve_customer_request($1) id',[id])).rows[0].id,true);
    expect(await approve()).toBe(await approve());expect((await db.query('select id from public.customers')).rows).toHaveLength(1);
    expect((await db.query<{candidate:unknown;assets:unknown}>('select candidate,assets from public.customer_detail_requests')).rows[0]).toEqual({candidate:{},assets:[]});
    await expect(asStaff(db,staff.admin,()=>db.query('select public.close_customer_request($1)',[id]))).rejects.toThrow('Cannot close');
  });
  it('requires uploaded objects before finalizing and approval, keeping pending images hidden from ordinary licence access',async()=>{
    const id=await create();
    const assets=await submit([{id:claim,side:'front',extension:'jpg'}]) as {path:string}[];
    expect(await service(async()=> (await db.query<{ok:boolean}>('select public.finish_customer_request_submission($1) ok',[claim])).rows[0].ok)).toBe(false);
    await db.query("insert into storage.objects(bucket_id,name) values('customer-licences',$1)",[assets[0].path]);
    expect(await asStaff(db,staff.admin,async()=> (await db.query("select * from storage.objects where bucket_id='customer-licences'")).rows)).toHaveLength(0);
    await service(()=>db.query('select public.finish_customer_request_submission($1)',[claim]));
    await asStaff(db,staff.admin,()=>db.query('select public.approve_customer_request($1)',[id]),true);
    expect(await asStaff(db,staff.admin,async()=> (await db.query('select id from public.customer_licence_images where ready')).rows)).toHaveLength(1);
  });
  it('keeps interrupted-upload paths for retryable cleanup, preventing late submission or approval',async()=>{
    const id=await create();await submit([{id:claim,side:'back',extension:'png'}]);
    await expect(asStaff(db,staff.admin,()=>db.query('select public.close_customer_request($1)',[id]))).rejects.toThrow('Upload in progress');
    await db.exec("update public.customer_detail_requests set upload_started_at=now()-interval '11 minutes'");
    const assets=await asStaff(db,staff.admin,async()=> (await db.query<{assets:unknown[]}>('select public.close_customer_request($1) assets',[id])).rows[0].assets,true);
    expect(assets).toHaveLength(1);expect(await verify()).toBe(false);
    expect(await service(async()=> (await db.query<{ok:boolean}>('select public.finish_customer_request_submission($1) ok',[claim])).rows[0].ok)).toBe(false);
    await expect(asStaff(db,staff.admin,()=>db.query('select public.approve_customer_request($1)',[id]))).rejects.toThrow('not ready');
    await asStaff(db,staff.admin,()=>db.query('select public.finish_customer_request_cleanup($1)',[id]),true);
    expect((await db.query<{candidate:unknown;assets:unknown;recipient:string}>('select candidate,assets,recipient from public.customer_detail_requests')).rows[0]).toEqual({candidate:{},assets:[],recipient:''});
  });
  it('blocks reset while a request is open, preserving pending uploads',async()=>{
    await create();await db.exec('update public.test_reset_control set enabled=true');
    await expect(db.query("select public.begin_test_data_reset($1,$2,'RESET TEST DATA')",[staff.admin,claim])).rejects.toThrow('Close and remove all customer detail requests');
  });
  it('validates contact and customer input without requiring a licence',()=>{
    expect(requestContactSchema.safeParse({channel:'email',recipient:'wrong'}).success).toBe(false);
    expect(requestContactSchema.safeParse({channel:'phone',recipient:'+44 7344 716719'}).success).toBe(true);
    expect(requestCustomerSchema.safeParse({...details,archived:false}).success).toBe(true);
    expect(requestCustomerSchema.safeParse({...details,email:'',archived:false}).success).toBe(false);
    expect(canManageRequests(['customers.read','customers.write'])).toBe(false);
  });
});
