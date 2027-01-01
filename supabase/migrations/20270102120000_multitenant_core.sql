begin;
-- Shared-schema multi-tenancy. Membership is stored in tenant_memberships, never
-- in user-editable JWT user_metadata. RLS always looks up the membership table so
-- a stale JWT cannot grant the wrong tenant after a switch or deactivation.

create table public.tenants (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(trim(name)) between 1 and 120),
  slug text not null unique check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' and char_length(slug) between 2 and 48),
  status text not null default 'active' check (status in ('pending','active','suspended')),
  invoice_prefix text not null default 'MX' check (invoice_prefix ~ '^[A-Z0-9]{2,6}$'),
  tagline text not null default '',
  logo_path text,
  contact_email text not null default '',
  contact_phone text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.tenant_memberships (
  user_id uuid not null references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete restrict,
  role text not null references public.roles(key),
  active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, tenant_id)
);
create index tenant_memberships_tenant_idx on public.tenant_memberships(tenant_id, active);

create table public.user_active_tenants (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete restrict,
  updated_at timestamptz not null default now()
);

-- Platform operators are not a tenant role. Empty until an operator is inserted
-- by a trusted bootstrap; no self-service grant path in this phase.
create table public.platform_admins (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

insert into public.roles(key,name,system_role) values
  ('owner','Owner',true),
  ('salesperson','Salesperson',true)
on conflict (key) do nothing;

insert into public.role_permissions(role_key,permission_key)
select 'owner', permission_key from public.role_permissions where role_key='admin'
on conflict do nothing;
insert into public.role_permissions(role_key,permission_key)
select 'salesperson', permission_key from public.role_permissions where role_key='sales'
on conflict do nothing;

-- Stable Hydra tenant so existing rows and tests can backfill deterministically.
insert into public.tenants(id,name,slug,status,invoice_prefix,tagline,contact_email,contact_phone)
values (
  '11111111-1111-4111-8111-111111111111',
  'Hydra Motors',
  'hydra-motors',
  'active',
  'HM',
  '',
  '',
  ''
);

insert into public.tenant_memberships(user_id,tenant_id,role,active)
select p.id,
  '11111111-1111-4111-8111-111111111111',
  case
    when p.role='admin' then 'owner'
    when p.role='sales' then 'salesperson'
    else p.role
  end,
  p.active
from public.profiles p
on conflict do nothing;

insert into public.user_active_tenants(user_id,tenant_id)
select m.user_id, m.tenant_id
from public.tenant_memberships m
where m.active
on conflict do nothing;

create function public.current_tenant_id() returns uuid
language sql stable security definer set search_path='' as $$
  with memberships as (
    select m.tenant_id
    from public.tenant_memberships m
    join public.tenants t on t.id=m.tenant_id
    where m.user_id=(select auth.uid()) and m.active and t.status='active'
  ), chosen as (
    select u.tenant_id
    from public.user_active_tenants u
    where u.user_id=(select auth.uid())
  )
  select case
    when exists(select 1 from chosen c join memberships m on m.tenant_id=c.tenant_id)
      then (select c.tenant_id from chosen c)
    when (select count(*) from memberships)=1
      then (select m.tenant_id from memberships m)
    else null
  end
$$;

create function public.require_tenant() returns uuid
language plpgsql stable security definer set search_path='' as $$
declare tid uuid;
begin
  tid := public.current_tenant_id();
  if tid is null then raise exception 'Access denied' using errcode='42501'; end if;
  return tid;
end $$;

create function public.is_platform_admin() returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.platform_admins where user_id=(select auth.uid()))
$$;

create or replace function public.is_active() returns boolean
language sql stable security definer set search_path='' as $$
  select public.current_tenant_id() is not null
$$;

create or replace function public.has_permission(permission text) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(
    select 1 from public.tenant_memberships m
    join public.role_permissions rp on rp.role_key=m.role
    where m.user_id=(select auth.uid())
      and m.tenant_id=public.current_tenant_id()
      and m.active
      and rp.permission_key=permission
  )
$$;

create or replace function public.effective_permissions() returns text[]
language sql stable security definer set search_path='' as $$
  select coalesce(array_agg(rp.permission_key order by rp.permission_key),array[]::text[])
  from public.tenant_memberships m
  join public.role_permissions rp on rp.role_key=m.role
  where m.user_id=(select auth.uid())
    and m.tenant_id=public.current_tenant_id()
    and m.active
$$;

create function public.set_active_tenant(target uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then raise exception 'Access denied' using errcode='42501'; end if;
  if not exists(
    select 1 from public.tenant_memberships m
    join public.tenants t on t.id=m.tenant_id
    where m.user_id=auth.uid() and m.tenant_id=target and m.active and t.status='active'
  ) then raise exception 'Access denied' using errcode='42501'; end if;
  insert into public.user_active_tenants(user_id,tenant_id) values(auth.uid(),target)
  on conflict (user_id) do update set tenant_id=excluded.tenant_id, updated_at=now();
end $$;

create function public.my_memberships() returns table(tenant_id uuid, tenant_name text, tenant_slug text, role text, active boolean, selected boolean)
language sql stable security definer set search_path='' as $$
  select m.tenant_id, t.name, t.slug, m.role, m.active, m.tenant_id=public.current_tenant_id()
  from public.tenant_memberships m
  join public.tenants t on t.id=m.tenant_id
  where m.user_id=(select auth.uid())
  order by t.name
$$;

revoke all on function public.current_tenant_id(), public.require_tenant(), public.is_platform_admin(), public.set_active_tenant(uuid), public.my_memberships() from public, anon;
grant execute on function public.current_tenant_id(), public.require_tenant(), public.is_platform_admin(), public.set_active_tenant(uuid), public.my_memberships() to authenticated;
grant execute on function public.is_active(), public.has_permission(text), public.effective_permissions() to authenticated;

alter table public.tenants enable row level security;
alter table public.tenant_memberships enable row level security;
alter table public.user_active_tenants enable row level security;
alter table public.platform_admins enable row level security;

revoke all on public.tenants, public.tenant_memberships, public.user_active_tenants, public.platform_admins from public, anon, authenticated;
grant select on public.tenants, public.tenant_memberships, public.user_active_tenants to authenticated;

create policy tenants_read on public.tenants for select to authenticated using (
  exists(select 1 from public.tenant_memberships m where m.tenant_id=id and m.user_id=(select auth.uid()) and m.active)
  or public.is_platform_admin()
);
create policy memberships_read on public.tenant_memberships for select to authenticated using (
  user_id=(select auth.uid())
  or (tenant_id=public.current_tenant_id() and public.has_permission('users.manage'))
);
create policy active_tenant_read on public.user_active_tenants for select to authenticated using (user_id=(select auth.uid()));
-- platform_admins has no client policies; membership is bootstrap-only.

commit;
