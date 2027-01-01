begin;

-- Every business policy is membership-scoped. Helpers already resolve the active tenant.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (
  id=(select auth.uid())
  or (
    public.has_permission('users.manage')
    and (
      exists(select 1 from public.tenant_memberships m where m.user_id=profiles.id and m.tenant_id=public.current_tenant_id())
      or not exists(select 1 from public.tenant_memberships m where m.user_id=profiles.id)
    )
  )
);

drop policy if exists roles_read on public.roles;
create policy roles_read on public.roles for select to authenticated using (
  public.is_active() and (tenant_id is null or tenant_id=public.current_tenant_id())
);
drop policy if exists permissions_read on public.permissions;
create policy permissions_read on public.permissions for select to authenticated using (public.is_active());
drop policy if exists role_permissions_read on public.role_permissions;
create policy role_permissions_read on public.role_permissions for select to authenticated using (
  public.is_active() and exists(
    select 1 from public.roles r where r.key=role_key and (r.tenant_id is null or r.tenant_id=public.current_tenant_id())
  )
);

drop policy if exists customers_read on public.customers;
drop policy if exists customers_insert on public.customers;
drop policy if exists customers_update on public.customers;
create policy customers_read on public.customers for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('customers.read'));
create policy customers_insert on public.customers for insert to authenticated with check (tenant_id=public.current_tenant_id() and public.has_permission('customers.write'));
create policy customers_update on public.customers for update to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('customers.write')) with check (tenant_id=public.current_tenant_id() and public.has_permission('customers.write'));

drop policy if exists vehicles_read on public.vehicles;
drop policy if exists vehicles_insert on public.vehicles;
drop policy if exists vehicles_update on public.vehicles;
create policy vehicles_read on public.vehicles for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('stock.read'));
create policy vehicles_insert on public.vehicles for insert to authenticated with check (tenant_id=public.current_tenant_id() and public.has_permission('stock.write'));
create policy vehicles_update on public.vehicles for update to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('stock.write')) with check (tenant_id=public.current_tenant_id() and public.has_permission('stock.write'));

drop policy if exists costs_read on public.vehicle_costs;
drop policy if exists costs_insert on public.vehicle_costs;
drop policy if exists costs_update on public.vehicle_costs;
create policy costs_read on public.vehicle_costs for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('costs.read'));
create policy costs_insert on public.vehicle_costs for insert to authenticated with check (tenant_id=public.current_tenant_id() and public.has_permission('costs.write'));
create policy costs_update on public.vehicle_costs for update to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('costs.write')) with check (tenant_id=public.current_tenant_id() and public.has_permission('costs.write'));

drop policy if exists photos_read on public.vehicle_photos;
drop policy if exists photos_insert on public.vehicle_photos;
drop policy if exists photos_update on public.vehicle_photos;
drop policy if exists photos_cleanup on public.vehicle_photos;
create policy photos_read on public.vehicle_photos for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('stock.read'));
create policy photos_insert on public.vehicle_photos for insert to authenticated with check (tenant_id=public.current_tenant_id() and public.has_permission('stock.write') and not ready);
create policy photos_update on public.vehicle_photos for update to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('stock.write')) with check (tenant_id=public.current_tenant_id() and public.has_permission('stock.write'));
create policy photos_cleanup on public.vehicle_photos for delete to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('stock.write') and not ready);

drop policy if exists billing_read on public.billing_settings;
create policy billing_read on public.billing_settings for select to authenticated using (tenant_id=public.current_tenant_id() and public.is_active());

drop policy if exists sales_read on public.sales;
create policy sales_read on public.sales for select to authenticated using (
  tenant_id=public.current_tenant_id() and public.is_active()
  and (public.has_permission('sales.read_all') or (created_by=(select auth.uid()) and public.has_permission('sales.write')))
);
drop policy if exists payments_read on public.payments;
create policy payments_read on public.payments for select to authenticated using (
  tenant_id=public.current_tenant_id() and exists(select 1 from public.sales s where s.id=sale_id and s.tenant_id=payments.tenant_id)
);
drop policy if exists invoices_read on public.invoices;
create policy invoices_read on public.invoices for select to authenticated using (
  tenant_id=public.current_tenant_id() and public.can_access_sale(sale_id) and (invoice_type<>'finance' or public.has_permission('finance.manage'))
);

drop policy if exists providers_read on public.finance_providers;
create policy providers_read on public.finance_providers for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('finance.manage'));
drop policy if exists finance_read on public.finance_invoices;
create policy finance_read on public.finance_invoices for select to authenticated using (tenant_id=public.current_tenant_id() and public.has_permission('finance.manage') and public.can_access_sale(sale_id));
drop policy if exists settlements_read on public.finance_settlements;
create policy settlements_read on public.finance_settlements for select to authenticated using (
  tenant_id=public.current_tenant_id() and exists(select 1 from public.finance_invoices f where f.id=invoice_id and f.tenant_id=finance_settlements.tenant_id)
);
drop policy if exists suppliers_read on public.supplier_invoices;
create policy suppliers_read on public.supplier_invoices for select to authenticated using (
  tenant_id=public.current_tenant_id() and public.has_permission('finance.manage') and (vehicle_id is null or public.has_permission('costs.read'))
);
drop policy if exists supplier_payments_read on public.supplier_payments;
create policy supplier_payments_read on public.supplier_payments for select to authenticated using (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id));
drop policy if exists supplier_docs_read on public.supplier_documents;
drop policy if exists supplier_docs_insert on public.supplier_documents;
drop policy if exists supplier_docs_update on public.supplier_documents;
drop policy if exists supplier_docs_cleanup on public.supplier_documents;
create policy supplier_docs_read on public.supplier_documents for select to authenticated using (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id));
create policy supplier_docs_insert on public.supplier_documents for insert to authenticated with check (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id) and not ready);
create policy supplier_docs_update on public.supplier_documents for update to authenticated using (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id)) with check (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id));
create policy supplier_docs_cleanup on public.supplier_documents for delete to authenticated using (tenant_id=public.current_tenant_id() and public.can_access_supplier(invoice_id) and not ready);

drop policy if exists licence_read on public.customer_licence_images;
drop policy if exists licence_insert on public.customer_licence_images;
drop policy if exists licence_finalize on public.customer_licence_images;
drop policy if exists licence_remove on public.customer_licence_images;
create policy licence_read on public.customer_licence_images for select to authenticated using (
  tenant_id=public.current_tenant_id() and public.has_permission('customers.read') and public.has_permission('customers.licence_read')
);
create policy licence_insert on public.customer_licence_images for insert to authenticated with check (
  tenant_id=public.current_tenant_id() and public.has_permission('customers.read') and public.has_permission('customers.licence_read')
  and public.has_permission('customers.licence_manage') and not ready
  and exists(select 1 from public.customers c where c.id=customer_id and c.tenant_id=customer_licence_images.tenant_id and not c.archived)
);
create policy licence_finalize on public.customer_licence_images for update to authenticated using (
  tenant_id=public.current_tenant_id() and public.has_permission('customers.read') and public.has_permission('customers.licence_read')
  and public.has_permission('customers.licence_manage') and not ready
) with check (
  tenant_id=public.current_tenant_id() and public.has_permission('customers.read') and public.has_permission('customers.licence_read')
  and public.has_permission('customers.licence_manage')
);
create policy licence_remove on public.customer_licence_images for delete to authenticated using (
  tenant_id=public.current_tenant_id() and public.has_permission('customers.read') and public.has_permission('customers.licence_read')
  and public.has_permission('customers.licence_manage')
);

drop policy if exists customer_requests_read on public.customer_detail_requests;
create policy customer_requests_read on public.customer_detail_requests for select to authenticated using (
  tenant_id=public.current_tenant_id()
  and public.has_permission('customers.read') and public.has_permission('customers.write')
  and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')
);

drop policy if exists audit_read on public.audit_logs;
create policy audit_read on public.audit_logs for select to authenticated using (
  tenant_id=public.current_tenant_id() and public.has_permission('audit.read') and case
    when entity = 'customers' then public.has_permission('customers.read')
    when entity = 'vehicles' then public.has_permission('stock.read')
    when entity = 'vehicle_costs' then public.has_permission('costs.read')
    when entity = 'vehicle_photos' then public.has_permission('stock.read')
    when entity = 'sales' then public.can_access_sale(coalesce(after_data->>'id', before_data->>'id')::uuid)
    when entity in ('payments', 'invoices') then public.can_access_sale(coalesce(after_data->>'sale_id', before_data->>'sale_id')::uuid)
      and (entity <> 'invoices' or coalesce(after_data->>'invoice_type', before_data->>'invoice_type') <> 'finance' or public.has_permission('finance.manage'))
    when entity = 'supplier_invoices' then public.can_access_supplier(coalesce(after_data->>'id', before_data->>'id')::uuid)
    when entity = 'supplier_payments' then public.can_access_supplier(coalesce(after_data->>'invoice_id', before_data->>'invoice_id')::uuid)
    when entity = 'supplier_documents' then public.can_access_supplier(coalesce(after_data->>'invoice_id', before_data->>'invoice_id')::uuid)
    when entity = 'finance_invoices' then public.has_permission('finance.manage') and public.can_access_sale(coalesce(after_data->>'sale_id', before_data->>'sale_id')::uuid)
    when entity = 'finance_settlements' then exists (
      select 1 from public.finance_invoices f
      where f.id = coalesce(after_data->>'invoice_id', before_data->>'invoice_id')::uuid
        and f.tenant_id=public.current_tenant_id()
    )
    when entity = 'finance_providers' then public.has_permission('finance.manage')
    when entity = 'profiles' then public.has_permission('users.manage')
    when entity in ('roles', 'role_permissions') then public.has_permission('roles.manage')
    when entity = 'billing_settings' then public.is_active()
    when entity = 'customer_licence_images' then public.has_permission('customers.read') and public.has_permission('customers.licence_read')
    when entity = 'customer_detail_requests' then
      public.has_permission('customers.read') and public.has_permission('customers.write')
      and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')
    when entity in ('test_reset_control', 'test_reset_jobs') then public.has_permission('users.manage')
    when entity in ('tenants','tenant_memberships') then public.has_permission('users.manage')
    else false
  end
);

-- Storage: object names must start with the caller's tenant and match a membership-scoped metadata row.
drop policy if exists hydra_photo_download on storage.objects;
drop policy if exists hydra_photo_upload on storage.objects;
drop policy if exists hydra_photo_cleanup on storage.objects;
drop policy if exists hydra_invoice_download on storage.objects;
drop policy if exists hydra_supplier_download on storage.objects;
drop policy if exists hydra_supplier_upload on storage.objects;
drop policy if exists hydra_supplier_cleanup on storage.objects;
drop policy if exists hydra_licence_download on storage.objects;
drop policy if exists hydra_licence_upload on storage.objects;
drop policy if exists hydra_licence_remove on storage.objects;

create policy tenant_photo_download on storage.objects for select to authenticated using (
  bucket_id='vehicle-photos' and public.has_permission('stock.read')
  and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.vehicle_photos p where p.path=name and p.tenant_id=public.current_tenant_id())
);
create policy tenant_photo_upload on storage.objects for insert to authenticated with check (
  bucket_id='vehicle-photos' and public.has_permission('stock.write')
  and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.vehicle_photos p where p.path=name and p.tenant_id=public.current_tenant_id() and not p.ready)
);
create policy tenant_photo_cleanup on storage.objects for delete to authenticated using (
  bucket_id='vehicle-photos' and public.has_permission('stock.write')
  and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.vehicle_photos p where p.path=name and p.tenant_id=public.current_tenant_id() and not p.ready)
);
create policy tenant_invoice_download on storage.objects for select to authenticated using (
  bucket_id='invoice-pdfs' and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.invoices i where i.document_path=name and i.tenant_id=public.current_tenant_id())
);
create policy tenant_supplier_download on storage.objects for select to authenticated using (
  bucket_id='supplier-documents' and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.supplier_documents d where d.path=name and d.tenant_id=public.current_tenant_id() and public.can_access_supplier(d.invoice_id))
);
create policy tenant_supplier_upload on storage.objects for insert to authenticated with check (
  bucket_id='supplier-documents' and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.supplier_documents d where d.path=name and d.tenant_id=public.current_tenant_id() and not d.ready and public.can_access_supplier(d.invoice_id))
);
create policy tenant_supplier_cleanup on storage.objects for delete to authenticated using (
  bucket_id='supplier-documents' and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.supplier_documents d where d.path=name and d.tenant_id=public.current_tenant_id() and not d.ready and public.can_access_supplier(d.invoice_id))
);
create policy tenant_licence_download on storage.objects for select to authenticated using (
  bucket_id='customer-licences' and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.customer_licence_images l where l.path=name and l.tenant_id=public.current_tenant_id() and (l.ready or public.has_permission('customers.licence_manage')))
);
create policy tenant_licence_upload on storage.objects for insert to authenticated with check (
  bucket_id='customer-licences' and public.has_permission('customers.licence_manage')
  and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.customer_licence_images l where l.path=name and l.tenant_id=public.current_tenant_id() and not l.ready)
);
create policy tenant_licence_remove on storage.objects for delete to authenticated using (
  bucket_id='customer-licences' and public.has_permission('customers.licence_manage')
  and name like public.current_tenant_id()::text || '/%'
  and exists(select 1 from public.customer_licence_images l where l.path=name and l.tenant_id=public.current_tenant_id())
);

commit;
