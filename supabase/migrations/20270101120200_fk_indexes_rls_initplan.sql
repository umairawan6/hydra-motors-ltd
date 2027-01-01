begin;
-- Covering indexes for foreign keys flagged by the performance advisor.
create index if not exists audit_logs_actor_id_idx on public.audit_logs(actor_id);
create index if not exists customer_detail_requests_approved_customer_id_idx on public.customer_detail_requests(approved_customer_id);
create index if not exists customer_detail_requests_created_by_idx on public.customer_detail_requests(created_by);
create index if not exists finance_invoices_provider_id_idx on public.finance_invoices(provider_id);
create index if not exists finance_invoices_sale_id_idx on public.finance_invoices(sale_id);
create index if not exists invoices_original_invoice_id_idx on public.invoices(original_invoice_id);
create index if not exists payments_created_by_idx on public.payments(created_by);
create index if not exists role_permissions_permission_key_idx on public.role_permissions(permission_key);
create index if not exists sales_customer_id_idx on public.sales(customer_id);
create index if not exists supplier_payments_created_by_idx on public.supplier_payments(created_by);
create index if not exists test_reset_jobs_actor_id_idx on public.test_reset_jobs(actor_id);

-- Evaluate auth.uid() once per statement rather than once per row.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using
  ((id = (select auth.uid()) and public.is_active()) or public.has_permission('users.manage'));

drop policy if exists sales_read on public.sales;
create policy sales_read on public.sales for select to authenticated using
  (public.is_active() and (public.has_permission('sales.read_all') or (created_by = (select auth.uid()) and public.has_permission('sales.write'))));
commit;
