begin;
-- Future objects in public must not inherit ALL grants for anon.
-- Authenticated keeps table/sequence defaults used by the current RLS model;
-- new tables still need RLS plus explicit GRANT/REVOKE in their migration.
-- Function EXECUTE for anon/PUBLIC is revoked so new RPCs are opt-in.
do $$
declare
  owner_name text;
begin
  foreach owner_name in array array[current_user, 'postgres', 'supabase_admin']
  loop
    if not exists(select 1 from pg_roles where rolname = owner_name) then
      continue;
    end if;
    begin
      execute format('alter default privileges for role %I in schema public revoke all on tables from anon', owner_name);
      execute format('alter default privileges for role %I in schema public revoke all on sequences from anon', owner_name);
      execute format('alter default privileges for role %I in schema public revoke all on functions from anon', owner_name);
      execute format('alter default privileges for role %I in schema public revoke all on functions from public', owner_name);
      execute format('alter default privileges for role %I in schema public grant select, insert, update, delete on tables to authenticated', owner_name);
      execute format('alter default privileges for role %I in schema public grant usage, select, update on sequences to authenticated', owner_name);
    exception
      when insufficient_privilege then
        raise notice 'Skipping default privileges for role %', owner_name;
    end;
  end loop;
end $$;
commit;
