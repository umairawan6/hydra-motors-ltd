begin;
-- profiles_read used tenant_memberships inside the policy. That subquery is
-- itself filtered by memberships_read, so another tenant's staff looked
-- membership-less and became visible to users.manage. These helpers bypass
-- that RLS view and keep search_path empty.

create function public.profile_shares_current_tenant(target uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(
    select 1 from public.tenant_memberships m
    where m.user_id=target and m.tenant_id=public.current_tenant_id()
  )
$$;

create function public.profile_has_any_membership(target uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.tenant_memberships m where m.user_id=target)
$$;

revoke all on function public.profile_shares_current_tenant(uuid), public.profile_has_any_membership(uuid) from public, anon;
grant execute on function public.profile_shares_current_tenant(uuid), public.profile_has_any_membership(uuid) to authenticated;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (
  id=(select auth.uid())
  or (
    public.has_permission('users.manage')
    and (
      public.profile_shares_current_tenant(id)
      or not public.profile_has_any_membership(id)
    )
  )
);

-- Covering indexes for tenant foreign keys flagged after Phase 1.
create index if not exists sales_tenant_customer_idx on public.sales(tenant_id, customer_id);
create index if not exists sales_tenant_vehicle_idx on public.sales(tenant_id, vehicle_id);
create index if not exists payments_tenant_sale_idx on public.payments(tenant_id, sale_id);
create index if not exists payments_tenant_original_idx on public.payments(tenant_id, original_payment_id);
create index if not exists payments_tenant_finance_invoice_idx on public.payments(tenant_id, finance_invoice_id);
create index if not exists invoices_tenant_original_idx on public.invoices(tenant_id, original_invoice_id);
create index if not exists vehicle_photos_tenant_vehicle_idx on public.vehicle_photos(tenant_id, vehicle_id);
create index if not exists finance_invoices_tenant_sale_idx on public.finance_invoices(tenant_id, sale_id);
create index if not exists finance_invoices_tenant_provider_idx on public.finance_invoices(tenant_id, provider_id);
create index if not exists finance_settlements_tenant_invoice_idx on public.finance_settlements(tenant_id, invoice_id);
create index if not exists finance_settlements_tenant_payment_idx on public.finance_settlements(tenant_id, payment_id);
create index if not exists supplier_invoices_tenant_vehicle_idx on public.supplier_invoices(tenant_id, vehicle_id);
create index if not exists supplier_payments_tenant_invoice_idx on public.supplier_payments(tenant_id, invoice_id);
create index if not exists supplier_payments_tenant_original_idx on public.supplier_payments(tenant_id, original_payment_id);
create index if not exists supplier_documents_tenant_invoice_idx on public.supplier_documents(tenant_id, invoice_id);
create index if not exists customer_detail_requests_tenant_customer_idx on public.customer_detail_requests(tenant_id, approved_customer_id);
create index if not exists tenant_memberships_role_idx on public.tenant_memberships(role);
create index if not exists user_active_tenants_tenant_id_idx on public.user_active_tenants(tenant_id);

commit;
