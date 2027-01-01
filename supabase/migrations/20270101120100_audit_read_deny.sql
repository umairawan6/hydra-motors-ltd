begin;
-- Deny unknown audit entities by default. Known entities keep the previous
-- permission checks so the activity log continues to work for authorised staff.
drop policy if exists audit_read on public.audit_logs;
create policy audit_read on public.audit_logs for select to authenticated using (
  public.has_permission('audit.read') and case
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
    else false
  end
);
commit;
