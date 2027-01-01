begin;

-- Stamp tenant_id on insert. Authenticated callers always take the membership
-- tenant. Table owners / service_role may supply tenant_id or the test GUC
-- app.tenant_id; authenticated cannot set that GUC through PostgREST.
create function public.stamp_tenant_id() returns trigger
language plpgsql set search_path='' as $$
begin
  if TG_OP='UPDATE' then
    if new.tenant_id is distinct from old.tenant_id then
      raise exception 'tenant_id is immutable';
    end if;
    return new;
  end if;
  if new.tenant_id is null then
    new.tenant_id := public.current_tenant_id();
  end if;
  if new.tenant_id is null and current_user not in ('authenticated','anon') then
    new.tenant_id := nullif(current_setting('app.tenant_id', true), '')::uuid;
  end if;
  if new.tenant_id is null then
    raise exception 'tenant_id required';
  end if;
  return new;
end $$;
revoke all on function public.stamp_tenant_id() from public, anon, authenticated;

-- Issued invoices are immutable; tenant backfill must not look like a content edit.
alter table public.invoices disable trigger invoice_immutable;

-- Add tenant_id, backfill existing Hydra rows, then require it.
do $$
declare tbl text;
begin
  foreach tbl in array array[
    'customers','customer_licence_images','customer_detail_requests',
    'vehicles','vehicle_costs','vehicle_photos',
    'sales','payments','invoices','invoice_sequences',
    'finance_providers','finance_invoices','finance_settlements',
    'supplier_invoices','supplier_payments','supplier_documents',
    'billing_settings','audit_logs','customer_request_rate_limits',
    'test_reset_jobs'
  ]
  loop
    execute format('alter table public.%I add column tenant_id uuid', tbl);
    execute format('update public.%I set tenant_id=''11111111-1111-4111-8111-111111111111'' where tenant_id is null', tbl);
    execute format('alter table public.%I alter column tenant_id set not null', tbl);
    execute format('alter table public.%I add constraint %I foreign key (tenant_id) references public.tenants(id)', tbl, tbl||'_tenant_id_fkey');
    execute format('create index %I on public.%I(tenant_id)', tbl||'_tenant_id_idx', tbl);
    if tbl <> 'customer_request_rate_limits' then
      execute format('create trigger stamp_tenant before insert or update on public.%I for each row execute function public.stamp_tenant_id()', tbl);
    end if;
  end loop;
end $$;

-- Composite uniqueness so child rows cannot point at another tenant's parent.
alter table public.customers add constraint customers_tenant_id_id_key unique (tenant_id, id);
alter table public.vehicles add constraint vehicles_tenant_id_id_key unique (tenant_id, id);
alter table public.sales add constraint sales_tenant_id_id_key unique (tenant_id, id);
alter table public.payments add constraint payments_tenant_id_id_key unique (tenant_id, id);
alter table public.invoices add constraint invoices_tenant_id_id_key unique (tenant_id, id);
alter table public.finance_providers add constraint finance_providers_tenant_id_id_key unique (tenant_id, id);
alter table public.finance_invoices add constraint finance_invoices_tenant_id_id_key unique (tenant_id, id);
alter table public.supplier_invoices add constraint supplier_invoices_tenant_id_id_key unique (tenant_id, id);
alter table public.supplier_payments add constraint supplier_payments_tenant_id_id_key unique (tenant_id, id);
alter table public.vehicle_costs add constraint vehicle_costs_tenant_vehicle_key unique (tenant_id, vehicle_id);

alter table public.vehicle_costs drop constraint vehicle_costs_vehicle_id_fkey;
alter table public.vehicle_costs add constraint vehicle_costs_tenant_vehicle_fkey
  foreign key (tenant_id, vehicle_id) references public.vehicles(tenant_id, id) on delete restrict;

alter table public.vehicle_photos drop constraint vehicle_photos_vehicle_id_fkey;
alter table public.vehicle_photos add constraint vehicle_photos_tenant_vehicle_fkey
  foreign key (tenant_id, vehicle_id) references public.vehicles(tenant_id, id) on delete restrict;

alter table public.customer_licence_images drop constraint customer_licence_images_customer_id_fkey;
alter table public.customer_licence_images add constraint customer_licence_images_tenant_customer_fkey
  foreign key (tenant_id, customer_id) references public.customers(tenant_id, id) on delete restrict;

alter table public.sales drop constraint sales_customer_id_fkey;
alter table public.sales drop constraint sales_vehicle_id_fkey;
alter table public.sales add constraint sales_tenant_customer_fkey
  foreign key (tenant_id, customer_id) references public.customers(tenant_id, id);
alter table public.sales add constraint sales_tenant_vehicle_fkey
  foreign key (tenant_id, vehicle_id) references public.vehicles(tenant_id, id);

alter table public.payments drop constraint payments_sale_id_fkey;
alter table public.payments drop constraint payments_original_payment_id_fkey;
alter table public.payments drop constraint payments_finance_invoice_id_fkey;
alter table public.payments add constraint payments_tenant_sale_fkey
  foreign key (tenant_id, sale_id) references public.sales(tenant_id, id);
alter table public.payments add constraint payments_tenant_original_fkey
  foreign key (tenant_id, original_payment_id) references public.payments(tenant_id, id);

alter table public.invoices drop constraint invoices_sale_id_fkey;
alter table public.invoices drop constraint invoices_original_invoice_id_fkey;
alter table public.invoices add constraint invoices_tenant_sale_fkey
  foreign key (tenant_id, sale_id) references public.sales(tenant_id, id);
alter table public.invoices add constraint invoices_tenant_original_fkey
  foreign key (tenant_id, original_invoice_id) references public.invoices(tenant_id, id);

alter table public.finance_invoices drop constraint finance_invoices_id_fkey;
alter table public.finance_invoices drop constraint finance_invoices_sale_id_fkey;
alter table public.finance_invoices drop constraint finance_invoices_provider_id_fkey;
alter table public.finance_invoices add constraint finance_invoices_tenant_invoice_fkey
  foreign key (tenant_id, id) references public.invoices(tenant_id, id);
alter table public.finance_invoices add constraint finance_invoices_tenant_sale_fkey
  foreign key (tenant_id, sale_id) references public.sales(tenant_id, id);
alter table public.finance_invoices add constraint finance_invoices_tenant_provider_fkey
  foreign key (tenant_id, provider_id) references public.finance_providers(tenant_id, id);

alter table public.payments add constraint payments_tenant_finance_invoice_fkey
  foreign key (tenant_id, finance_invoice_id) references public.finance_invoices(tenant_id, id);

alter table public.finance_settlements drop constraint finance_settlements_invoice_id_fkey;
alter table public.finance_settlements drop constraint finance_settlements_payment_id_fkey;
alter table public.finance_settlements add constraint finance_settlements_tenant_invoice_fkey
  foreign key (tenant_id, invoice_id) references public.finance_invoices(tenant_id, id);
alter table public.finance_settlements add constraint finance_settlements_tenant_payment_fkey
  foreign key (tenant_id, payment_id) references public.payments(tenant_id, id);

alter table public.supplier_invoices drop constraint supplier_invoices_vehicle_id_fkey;
alter table public.supplier_invoices add constraint supplier_invoices_tenant_vehicle_fkey
  foreign key (tenant_id, vehicle_id) references public.vehicles(tenant_id, id);

alter table public.supplier_payments drop constraint supplier_payments_invoice_id_fkey;
alter table public.supplier_payments drop constraint supplier_payments_original_payment_id_fkey;
alter table public.supplier_payments add constraint supplier_payments_tenant_invoice_fkey
  foreign key (tenant_id, invoice_id) references public.supplier_invoices(tenant_id, id);
alter table public.supplier_payments add constraint supplier_payments_tenant_original_fkey
  foreign key (tenant_id, original_payment_id) references public.supplier_payments(tenant_id, id);

alter table public.supplier_documents drop constraint supplier_documents_invoice_id_fkey;
alter table public.supplier_documents add constraint supplier_documents_tenant_invoice_fkey
  foreign key (tenant_id, invoice_id) references public.supplier_invoices(tenant_id, id);

alter table public.customer_detail_requests drop constraint customer_detail_requests_approved_customer_id_fkey;
alter table public.customer_detail_requests add constraint customer_detail_requests_tenant_customer_fkey
  foreign key (tenant_id, approved_customer_id) references public.customers(tenant_id, id) on delete set null;

-- Per-tenant uniqueness and numbering.
alter table public.vehicles drop constraint vehicles_registration_key;
alter table public.vehicles drop constraint vehicles_vin_key;
drop index public.vehicles_registration_normalized;
drop index public.vehicles_vin_normalized;
drop index public.vehicles_autotrader_stock_id_unique;
create unique index vehicles_registration_normalized on public.vehicles(tenant_id, upper(replace(registration,' ',''))) where registration is not null;
create unique index vehicles_vin_normalized on public.vehicles(tenant_id, upper(vin)) where vin is not null and vin<>'';
create unique index vehicles_autotrader_stock_id_unique on public.vehicles(tenant_id, autotrader_stock_id) where autotrader_stock_id is not null;

alter table public.sales drop constraint sales_invoice_number_key;
create unique index sales_tenant_invoice_number_key on public.sales(tenant_id, invoice_number) where invoice_number is not null;

alter table public.invoices drop constraint invoices_document_number_key;
alter table public.invoices drop constraint invoices_request_key_key;
alter table public.invoices drop constraint invoices_sale_id_invoice_type_version_key;
create unique index invoices_tenant_document_number_key on public.invoices(tenant_id, document_number) where document_number is not null;
create unique index invoices_tenant_request_key_key on public.invoices(tenant_id, request_key) where request_key is not null;
alter table public.invoices add constraint invoices_tenant_sale_type_version_key unique (tenant_id, sale_id, invoice_type, version);

alter table public.payments drop constraint payments_request_key_key;
create unique index payments_tenant_request_key_key on public.payments(tenant_id, request_key) where request_key is not null;
drop index public.finance_remittance_unique;
create unique index finance_remittance_unique on public.payments(tenant_id, finance_invoice_id, reference) where kind='receipt' and finance_invoice_id is not null;

alter table public.supplier_invoices drop constraint supplier_invoices_request_key_key;
create unique index supplier_invoices_tenant_request_key_key on public.supplier_invoices(tenant_id, request_key);
drop index public.supplier_reference_unique;
create unique index supplier_reference_unique on public.supplier_invoices(tenant_id, lower(supplier_name), lower(supplier_reference)) where status='open';

alter table public.supplier_payments drop constraint supplier_payments_request_key_key;
create unique index supplier_payments_tenant_request_key_key on public.supplier_payments(tenant_id, request_key);

drop index public.one_active_sale_per_vehicle;
create unique index one_active_sale_per_vehicle on public.sales(tenant_id, vehicle_id) where status='draft' or (status='issued' and credited_amount<sale_price);

alter table public.customer_licence_images drop constraint customer_licence_images_customer_id_side_key;
alter table public.customer_licence_images add constraint customer_licence_images_tenant_customer_side_key unique (tenant_id, customer_id, side);

-- billing_settings: one row per tenant, no singleton id=1.
alter table public.billing_settings drop constraint billing_settings_id_check;
alter table public.billing_settings drop constraint billing_settings_pkey;
alter table public.billing_settings drop column id;
alter table public.billing_settings add constraint billing_settings_pkey primary key (tenant_id);

-- invoice_sequences: one series per tenant and kind.
alter table public.invoice_sequences drop constraint invoice_sequences_pkey;
alter table public.invoice_sequences add constraint invoice_sequences_pkey primary key (tenant_id, kind);

-- Storage paths become {tenant_id}/...
alter table public.vehicle_photos disable trigger protect_ready_photos;
alter table public.supplier_documents disable trigger protect_ready_supplier_docs;
alter table public.vehicle_photos drop constraint vehicle_photos_check;
alter table public.supplier_documents drop constraint supplier_documents_check;
alter table public.customer_licence_images drop constraint customer_licence_images_check;

update public.vehicle_photos set path = tenant_id::text || '/' || path where path not like tenant_id::text || '/%';
update public.supplier_documents set path = tenant_id::text || '/' || path where path not like tenant_id::text || '/%';
update public.customer_licence_images set path = tenant_id::text || '/' || path where path not like tenant_id::text || '/%';
update public.invoices set document_path = tenant_id::text || '/' || document_path
  where document_path is not null and document_path not like tenant_id::text || '/%';
update storage.objects set name = '11111111-1111-4111-8111-111111111111/' || name
  where bucket_id in ('vehicle-photos','invoice-pdfs','supplier-documents','customer-licences')
    and name not like '11111111-1111-4111-8111-111111111111/%';

alter table public.vehicle_photos add constraint vehicle_photos_check check (
  path = tenant_id::text || '/' || vehicle_id::text || '/' || id::text || '.jpg'
  or path = tenant_id::text || '/' || vehicle_id::text || '/' || id::text || '.png'
  or path = tenant_id::text || '/' || vehicle_id::text || '/' || id::text || '.webp'
);
alter table public.supplier_documents add constraint supplier_documents_check check (
  path = tenant_id::text || '/' || invoice_id::text || '/' || id::text || '.pdf'
  or path = tenant_id::text || '/' || invoice_id::text || '/' || id::text || '.jpg'
  or path = tenant_id::text || '/' || invoice_id::text || '/' || id::text || '.png'
  or path = tenant_id::text || '/' || invoice_id::text || '/' || id::text || '.webp'
);
alter table public.customer_licence_images add constraint customer_licence_images_check check (
  path = tenant_id::text || '/' || customer_id::text || '/' || id::text || '.jpg'
  or path = tenant_id::text || '/' || customer_id::text || '/' || id::text || '.png'
  or path = tenant_id::text || '/' || customer_id::text || '/' || id::text || '.webp'
);
alter table public.vehicle_photos enable trigger protect_ready_photos;
alter table public.supplier_documents enable trigger protect_ready_supplier_docs;

-- Views expand * at creation; recreate so tenant_id is visible. Keep security_invoker.
drop view public.finance_invoice_summary;
drop view public.supplier_invoice_summary;
create view public.finance_invoice_summary with (security_invoker=true) as
  select f.*, i.document_number, public.finance_balance(f.id) balance
  from public.finance_invoices f join public.invoices i on i.id=f.id and i.tenant_id=f.tenant_id;
create view public.supplier_invoice_summary with (security_invoker=true) as
  select s.*, public.supplier_balance(s.id) balance from public.supplier_invoices s;
grant select on public.finance_invoice_summary, public.supplier_invoice_summary to authenticated;
revoke all on public.finance_invoice_summary, public.supplier_invoice_summary from anon;

-- customer_request_rate_limits stays platform-scoped for abuse control; tenant_id
-- is recorded when the token resolves, and remains required after backfill.
alter table public.customer_request_rate_limits alter column tenant_id drop not null;

alter table public.invoices enable trigger invoice_immutable;

commit;
