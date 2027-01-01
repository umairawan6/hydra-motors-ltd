import {randomUUID} from 'node:crypto';
import {beforeAll,afterAll,describe,expect,it} from 'vitest';
import type {PGlite} from '@electric-sql/pglite';
import {database,asStaff,staff,hydraTenant,valueRidesTenant,tenantObjectPath} from './helpers/database';

const rival={owner:'10000000-0000-4000-8000-000000000099'};
const hydraCustomer='20000000-0000-4000-8000-0000000000a1';
const rivalCustomer='20000000-0000-4000-8000-0000000000b1';
const hydraVehicle='30000000-0000-4000-8000-0000000000a1';
const rivalVehicle='30000000-0000-4000-8000-0000000000b1';

let db:PGlite;
beforeAll(async()=>{
  db=await database();
  await db.query('insert into auth.users(id,email) values($1,$2)',[rival.owner,'value.owner@example.com']);
  await db.query(`insert into public.tenants(id,name,slug,status,invoice_prefix) values($1,'Value Rides','value-rides','active','VR')`,[valueRidesTenant]);
  await db.query(`insert into public.invoice_sequences(tenant_id,kind) values($1,'customer'),($1,'credit'),($1,'finance')`,[valueRidesTenant]);
  await db.query(`insert into public.tenant_memberships(user_id,tenant_id,role,active) values($1,$2,'owner',true)`,[rival.owner,valueRidesTenant]);
  await db.query(`insert into public.user_active_tenants(user_id,tenant_id) values($1,$2)`,[rival.owner,valueRidesTenant]);
  await db.query(`insert into public.billing_settings(tenant_id,company_name,address,registration_number,terms,approved) values
    ($1,'Hydra','Address','H1','Terms',true),($2,'Value','Address','V1','Terms',true)`,[hydraTenant,valueRidesTenant]);
  await db.query(`insert into public.customers(id,tenant_id,full_name,address) values
    ($1,$2,'Hydra customer','Hydra address'),($3,$4,'Value customer','Value address')`,[hydraCustomer,hydraTenant,rivalCustomer,valueRidesTenant]);
  await db.query(`insert into public.vehicles(id,tenant_id,registration,make,model,status) values
    ($1,$2,'TE57 AAA','Ford','Focus','available'),($3,$4,'TE57 AAA','Vauxhall','Corsa','available')`,[hydraVehicle,hydraTenant,rivalVehicle,valueRidesTenant]);
  await db.query(`insert into public.vehicle_costs(tenant_id,vehicle_id,purchase_cost) values($1,$2,1000),($3,$4,2000)`,[hydraTenant,hydraVehicle,valueRidesTenant,rivalVehicle]);
  await db.query(`insert into public.audit_logs(tenant_id,action,entity,entity_id) values($1,'insert','customers',$2),($3,'insert','customers',$4)`,[hydraTenant,hydraCustomer,valueRidesTenant,rivalCustomer]);
},60000);
afterAll(async()=>{await db?.close();});

describe('cross-tenant isolation',()=>{
  it('enables RLS on every public table',async()=>{
    const missing=await db.query<{relname:string}>(`select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity order by 1`);
    expect(missing.rows).toEqual([]);
  });

  it.each(['customers','vehicles','vehicle_costs','sales','payments','invoices','finance_providers','supplier_invoices','billing_settings','audit_logs'])('hides %s rows from the other tenant',async table=>{
    const hydra=await asStaff(db,staff.admin,sql=>sql.query<{tenant_id:string}>(`select tenant_id from public.${table}`));
    const value=await asStaff(db,rival.owner,sql=>sql.query<{tenant_id:string}>(`select tenant_id from public.${table}`));
    expect(hydra.rows.every(row=>row.tenant_id===hydraTenant)).toBe(true);
    expect(value.rows.every(row=>row.tenant_id===valueRidesTenant)).toBe(true);
    if(table==='customers' || table==='vehicles' || table==='billing_settings') {
      expect(hydra.rows.length).toBeGreaterThan(0);
      expect(value.rows.length).toBeGreaterThan(0);
    }
  });

  it('hides the other tenant owner profile from a users.manage caller',async()=>{
    const hydra=await asStaff(db,staff.admin,sql=>sql.query<{id:string;email:string}>('select id,email from profiles order by email'));
    const value=await asStaff(db,rival.owner,sql=>sql.query<{id:string;email:string}>('select id,email from profiles order by email'));
    expect(hydra.rows.map(row=>row.id)).not.toContain(rival.owner);
    expect(value.rows.map(row=>row.id)).not.toContain(staff.admin);
    expect(hydra.rows.some(row=>row.id===staff.admin)).toBe(true);
    expect(value.rows.some(row=>row.id===rival.owner)).toBe(true);
    expect(hydra.rows.map(row=>row.email)).not.toContain('value.owner@example.com');
  });

  it('lets two tenants keep the same registration and VIN',async()=>{
    const hydra=await asStaff(db,staff.admin,sql=>sql.query<{registration:string}>('select registration from vehicles'));
    const value=await asStaff(db,rival.owner,sql=>sql.query<{registration:string}>('select registration from vehicles'));
    expect(hydra.rows.map(row=>row.registration)).toEqual(['TE57 AAA']);
    expect(value.rows.map(row=>row.registration)).toEqual(['TE57 AAA']);
  });

  it('blocks RPCs from reading or mutating the other tenant by id',async()=>{
    await expect(asStaff(db,staff.admin,sql=>sql.query('select save_customer($1::jsonb,1)',[JSON.stringify({id:rivalCustomer,full_name:'Stolen'})]))).rejects.toThrow();
    await expect(asStaff(db,staff.admin,sql=>sql.query('select save_vehicle_costs($1,1,0,0,1)',[rivalVehicle]))).rejects.toThrow();
    await expect(asStaff(db,staff.admin,sql=>sql.query('select sale_balance($1)',[randomUUID()]))).rejects.toThrow();
    const stolen=await asStaff(db,staff.admin,sql=>sql.query('select id from customers where id=$1',[rivalCustomer]));
    expect(stolen.rows).toHaveLength(0);
    const report=await asStaff(db,staff.admin,sql=>sql.query<{report:{summary:{sales_count:number}}}>("select sales_profit_report('2026-01-01','2026-12-31') report"));
    expect(report.rows[0].report.summary.sales_count).toBe(0);
  });

  it('scopes views to the caller tenant',async()=>{
    const hydra=await asStaff(db,staff.accountant,sql=>sql.query<{tenant_id:string}>('select tenant_id from finance_invoice_summary'));
    const value=await asStaff(db,rival.owner,sql=>sql.query<{tenant_id:string}>('select tenant_id from supplier_invoice_summary'));
    expect(hydra.rows.every(row=>row.tenant_id===hydraTenant)).toBe(true);
    expect(value.rows.every(row=>row.tenant_id===valueRidesTenant)).toBe(true);
  });

  it('rejects storage paths that belong to the other tenant',async()=>{
    const photo=randomUUID();
    const hydraPath=tenantObjectPath(hydraVehicle,`${photo}.png`);
    await asStaff(db,staff.admin,async sql=>{
      await sql.query('insert into vehicle_photos(id,vehicle_id,path) values($1,$2,$3)',[photo,hydraVehicle,hydraPath]);
      await sql.query("insert into storage.objects(bucket_id,name) values('vehicle-photos',$1)",[hydraPath]);
    },true);
    const seen=await asStaff(db,rival.owner,sql=>sql.query("select name from storage.objects where bucket_id='vehicle-photos'"));
    expect(seen.rows).toHaveLength(0);
    await expect(asStaff(db,rival.owner,sql=>sql.query("insert into storage.objects(bucket_id,name) values('vehicle-photos',$1)",[hydraPath]))).rejects.toThrow();
  });

  it('resolves the public customer-details token to its own tenant only',async()=>{
    const token='d'.repeat(64),code='e'.repeat(64);
    await asStaff(db,staff.admin,sql=>sql.query('select create_customer_request($1,$2,$3,$4)',['buyer@example.test','email',token,code]),true);
    await db.exec('set role service_role');
    try {
      expect((await db.query<{ok:boolean}>('select verify_customer_request($1,$2) ok',[token,code])).rows[0].ok).toBe(true);
      const row=(await db.query<{tenant_id:string}>('select tenant_id from customer_detail_requests where token_hash=$1',[token])).rows[0];
      expect(row.tenant_id).toBe(hydraTenant);
    } finally { await db.exec('reset role'); }
    const leaked=await asStaff(db,rival.owner,sql=>sql.query('select id from customer_detail_requests'));
    expect(leaked.rows).toHaveLength(0);
    const own=await asStaff(db,staff.admin,sql=>sql.query('select id from customer_detail_requests'));
    expect(own.rows.length).toBeGreaterThan(0);
  });

  it('keeps a tenant reset from deleting the other tenant',async()=>{
    await db.exec("update customer_detail_requests set status='discarded'");
    await db.exec('update test_reset_control set enabled=true');
    await db.exec('set role service_role');
    try {
      await db.query("select begin_test_data_reset($1,$2,'RESET TEST DATA')",[staff.admin,randomUUID()]);
    } finally { await db.exec('reset role'); }
    expect((await db.query('select id from customers where tenant_id=$1',[valueRidesTenant])).rows).toHaveLength(1);
    expect((await db.query('select id from customers where tenant_id=$1',[hydraTenant])).rows).toHaveLength(0);
  });
});
