import {beforeAll,afterAll,describe,expect,it} from 'vitest';
import type {PGlite} from '@electric-sql/pglite';
import {database,asStaff,staff} from './helpers/database';

let db:PGlite;
beforeAll(async()=>{db=await database();});
afterAll(async()=>{await db?.close();});

describe('phase 0 database hardening',()=>{
  it('enables RLS on every public table',async()=>{
    const missing=await db.query<{relname:string}>(`
      select c.relname from pg_class c
      join pg_namespace n on n.oid=c.relnamespace
      where n.nspname='public' and c.relkind='r' and not c.relrowsecurity
      order by 1`);
    expect(missing.rows).toEqual([]);
  });

  it('denies unknown audit entities and keeps intended staff audit access',async()=>{
    await db.query(`insert into public.audit_logs(actor_id,action,entity,entity_id) values
      ($1,'update','profiles',$1),
      ($1,'insert','roles',null),
      ($1,'insert','unknown_future_entity',null)`,[staff.admin]);
    const visible=await asStaff(db,staff.admin,async sql=>(await sql.query<{entity:string}>(
      "select distinct entity from public.audit_logs where entity in ('profiles','roles','unknown_future_entity') order by entity"
    )).rows.map(row=>row.entity));
    expect(visible).toEqual(['profiles','roles']);
    const hidden=await asStaff(db,staff.admin,async sql=>(await sql.query("select id from public.audit_logs where entity='unknown_future_entity'")).rows);
    expect(hidden).toHaveLength(0);
    const salesVisible=await asStaff(db,staff.sales,async sql=>(await sql.query('select id from public.audit_logs')).rows);
    expect(salesVisible).toHaveLength(0);
  });

  it('does not grant anon privileges on tables created after the default-privilege lockdown',async()=>{
    await db.exec('create table public.privilege_probe(id integer primary key)');
    try {
      const grants=await db.query<{grantee:string;privilege_type:string}>(`
        select grantee,privilege_type from information_schema.role_table_grants
        where table_schema='public' and table_name='privilege_probe' and grantee in ('anon','authenticated')
        order by 1,2`);
      expect(grants.rows.filter(row=>row.grantee==='anon')).toEqual([]);
      expect(grants.rows.some(row=>row.grantee==='authenticated' && row.privilege_type==='SELECT')).toBe(true);
    } finally {
      await db.exec('drop table public.privilege_probe');
    }
  });

  it('rate-limits public customer-request attempts by IP and token',async()=>{
    const ip='a'.repeat(64),token='b'.repeat(64);
    await db.exec('set role service_role');
    try {
      for(let i=0;i<20;i++) {
        expect((await db.query<{ok:boolean}>('select public.check_customer_request_rate_limit($1,$2,$3) ok',[ip,token,'verify'])).rows[0].ok).toBe(true);
      }
      expect((await db.query<{ok:boolean}>('select public.check_customer_request_rate_limit($1,$2,$3) ok',[ip,token,'verify'])).rows[0].ok).toBe(false);
    } finally {
      await db.exec('reset role');
    }
    await expect(asStaff(db,null,sql=>sql.query('select public.check_customer_request_rate_limit($1,$2,$3)',[ip,token,'verify']))).rejects.toThrow();
  });
});
