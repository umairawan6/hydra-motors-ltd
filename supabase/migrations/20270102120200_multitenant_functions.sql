begin;

create or replace function public.protect_invoice_snapshot() returns trigger language plpgsql set search_path='' as $$ begin
  if (to_jsonb(new)-'document_path'-'pdf_status'-'tenant_id') is distinct from (to_jsonb(old)-'document_path'-'pdf_status'-'tenant_id') then raise exception 'Issued invoices are immutable'; end if; return new;
end $$;

alter table public.roles add column if not exists tenant_id uuid references public.tenants(id);
create index if not exists roles_tenant_id_idx on public.roles(tenant_id);

create or replace function public.audit_access_change() returns trigger
language plpgsql security definer set search_path='' as $$
declare tid uuid;
begin
  tid := coalesce((to_jsonb(new)->>'tenant_id')::uuid, (to_jsonb(old)->>'tenant_id')::uuid, public.current_tenant_id(),
    nullif(current_setting('app.tenant_id', true), '')::uuid,
    '11111111-1111-4111-8111-111111111111'::uuid);
  insert into public.audit_logs(actor_id,action,entity,entity_id,before_data,after_data,tenant_id) values(
    auth.uid(), lower(TG_OP), TG_TABLE_NAME,
    case when TG_TABLE_NAME='billing_settings' then null else coalesce(to_jsonb(new)->>'id',to_jsonb(old)->>'id',to_jsonb(new)->>'vehicle_id',to_jsonb(old)->>'vehicle_id')::uuid end,
    case when TG_OP<>'INSERT' then to_jsonb(old) else null end,
    case when TG_OP<>'DELETE' then to_jsonb(new) else null end,
    tid);
  return coalesce(new,old);
end $$;

create or replace function public.can_access_sale(target uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select public.is_active() and exists(
    select 1 from public.sales
    where id=target and tenant_id=public.current_tenant_id()
      and (public.has_permission('sales.read_all') or (created_by=auth.uid() and public.has_permission('sales.write')))
  )
$$;

create or replace function public.can_access_supplier(target uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select public.has_permission('finance.manage') and exists(
    select 1 from public.supplier_invoices
    where id=target and tenant_id=public.current_tenant_id()
      and (vehicle_id is null or public.has_permission('costs.read'))
  )
$$;

create or replace function public.sale_balance(target uuid) returns numeric
language plpgsql stable security definer set search_path='' as $$
declare result numeric; tenant uuid; begin
  tenant := public.require_tenant();
  if not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
  select s.sale_price-s.credited_amount-coalesce((select sum(case when p.kind='receipt' then p.amount else -p.amount end) from public.payments p where p.sale_id=s.id and p.tenant_id=tenant),0)
    into result from public.sales s where s.id=target and s.tenant_id=tenant;
  return result;
end $$;

create or replace function public.next_invoice_number(document_kind text) returns text
language plpgsql security definer set search_path='' as $$
declare counter bigint; result text; tenant uuid; prefix text; begin
  tenant := public.require_tenant();
  select invoice_prefix into prefix from public.tenants where id=tenant;
  loop
    update public.invoice_sequences set next_value=next_value+1 where tenant_id=tenant and kind=document_kind returning next_value-1 into counter;
    if not found then raise exception 'Unknown invoice series'; end if;
    result:=prefix||'-'||case document_kind when 'customer' then 'S' when 'credit' then 'C' else 'F' end||'-'||lpad(counter::text,greatest(6,length(counter::text)),'0');
    exit when not exists(select 1 from public.invoices where tenant_id=tenant and document_number=result)
      and not exists(select 1 from public.sales where tenant_id=tenant and invoice_number=result);
  end loop; return result;
end $$;

create or replace function public.save_billing_settings(payload jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid; actor_role text; default_terms text;
begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if payload ? 'sale_terms' and char_length(trim(coalesce(payload->>'sale_terms',''))) not between 1 and 10000 then raise exception 'Enter full sale terms (maximum 10000 characters)';end if;
  select role into actor_role from public.tenant_memberships where user_id=auth.uid() and tenant_id=tenant and active;
  if actor_role is null or actor_role not in ('owner','admin') then raise exception 'Access denied' using errcode='42501'; end if;
  if payload is null or char_length(trim(coalesce(payload->>'company_name',''))) not between 1 and 120
    or char_length(trim(coalesce(payload->>'address',''))) not between 1 and 1000
    or char_length(trim(coalesce(payload->>'registration_number',''))) not between 1 and 40
    or char_length(trim(coalesce(payload->>'terms',''))) not between 1 and 5000
    or char_length(coalesce(payload->>'email',''))>254 or char_length(coalesce(payload->>'phone',''))>40
    or char_length(coalesce(payload->>'payment_details',''))>1000
    or not coalesce((payload->>'approved')::boolean,false) then raise exception 'Confirm valid dealership details and invoice terms'; end if;
  default_terms := 'TERMS & CONDITIONS OF SALE'||chr(10)||'These terms are set by '||trim(payload->>'company_name')||'. Confirm the full wording before issuing invoices.';
  insert into public.billing_settings(tenant_id,company_name,address,registration_number,email,phone,payment_details,terms,sale_terms,approved)
    values(tenant,trim(payload->>'company_name'),trim(payload->>'address'),trim(payload->>'registration_number'),coalesce(payload->>'email',''),coalesce(payload->>'phone',''),coalesce(payload->>'payment_details',''),trim(payload->>'terms'),coalesce(payload->>'sale_terms',(select sale_terms from public.billing_settings where tenant_id=tenant),default_terms),true)
    on conflict(tenant_id) do update set company_name=excluded.company_name,address=excluded.address,registration_number=excluded.registration_number,email=excluded.email,phone=excluded.phone,payment_details=excluded.payment_details,terms=excluded.terms,sale_terms=excluded.sale_terms,approved=true,updated_at=now();
  update public.tenants set name=trim(payload->>'company_name'), contact_email=coalesce(payload->>'email',''), contact_phone=coalesce(payload->>'phone',''), updated_at=now() where id=tenant;
end $$;

create or replace function public.save_customer(payload jsonb, expected_version integer) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid; tenant uuid; begin
  tenant := public.require_tenant();
  if not public.has_permission('customers.write') then raise exception 'Access denied' using errcode='42501'; end if;
  if payload is null or char_length(trim(coalesce(payload->>'full_name',''))) not between 1 and 120
    or char_length(coalesce(payload->>'email',''))>254 or char_length(coalesce(payload->>'phone',''))>40
    or char_length(coalesce(payload->>'address',''))>1000 then raise exception 'Invalid customer details'; end if;
  target:=nullif(payload->>'id','')::uuid;
  if target is null then
    insert into public.customers(tenant_id,full_name,email,phone,address) values(tenant,trim(payload->>'full_name'),nullif(trim(payload->>'email'),''),nullif(trim(payload->>'phone'),''),nullif(trim(payload->>'address'),'')) returning id into target;
  else
    update public.customers set full_name=trim(payload->>'full_name'),email=nullif(trim(payload->>'email'),''),phone=nullif(trim(payload->>'phone'),''),address=nullif(trim(payload->>'address'),''),archived=coalesce((payload->>'archived')::boolean,false),version=version+1,updated_at=now()
      where id=target and tenant_id=tenant and version=expected_version;
    if not found then raise exception 'Record changed. Refresh before saving'; end if;
  end if;
  return target;
end $$;

create or replace function public.save_vehicle(payload jsonb, expected_version integer) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid; previous public.vehicles; desired text; reg text; brand text; variant text; year_value integer; miles integer; asking numeric; transmission text; fuel text; tenant uuid;
begin
  tenant := public.require_tenant();
  if not public.has_permission('stock.write') then raise exception 'Access denied' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(8141402);
  desired:=coalesce(payload->>'status','available');target:=nullif(payload->>'id','')::uuid;
  reg:=nullif(upper(replace(trim(payload->>'registration'),' ','')),'');brand:=nullif(trim(payload->>'make'),'');variant:=nullif(trim(payload->>'model'),'');
  year_value:=nullif(payload->>'model_year','')::integer;miles:=nullif(payload->>'mileage','')::integer;
  fuel:=nullif(payload->>'fuel_type','');
  if fuel is not null and fuel not in ('petrol','diesel','hybrid','diesel_hybrid','electric') then raise exception 'Invalid fuel type';end if;
  asking:=nullif(payload->>'asking_price','')::numeric;transmission:=nullif(payload->>'gearbox','');
  if (asking is not null and (asking<0 or asking>9999999999.99 or asking<>round(asking,2) or asking::text in ('NaN','Infinity','-Infinity'))) or (transmission is not null and transmission not in ('automatic','manual')) then raise exception 'Invalid stock price or gearbox';end if;
  if payload is null or desired not in ('draft','available','reserved','sold','archived')
    or char_length(coalesce(reg,''))>20 or char_length(coalesce(brand,''))>80 or char_length(coalesce(variant,''))>120
    or char_length(coalesce(payload->>'vin',''))>40 or miles<0 or miles>999999999
    or (year_value is not null and year_value not between 1900 and 2100) then raise exception 'Invalid vehicle details';end if;
  if target is not null then
    select * into previous from public.vehicles where id=target and tenant_id=tenant for update;
    if not found or previous.version<>expected_version then raise exception 'Record changed. Refresh before saving';end if;
    if (previous.status='sold' or desired='sold') and desired<>previous.status then raise exception 'Use the invoice return workflow to change sold stock';end if;
  elsif desired='sold' then raise exception 'Only invoice issuance can mark stock sold';end if;
  if desired not in ('draft','archived') and (reg is null or brand is null or variant is null or year_value is null or miles is null) then
    raise exception 'Complete registration, make, model, year and mileage before marking a vehicle available.';end if;
  if target is null then
    insert into public.vehicles(tenant_id,registration,vin,make,model,model_year,mileage,status,purchase_date,asking_price,gearbox,fuel_type)
      values(tenant,reg,nullif(upper(trim(payload->>'vin')),''),brand,variant,year_value,miles,desired,nullif(payload->>'purchase_date','')::date,asking,transmission,fuel) returning id into target;
  else
    update public.vehicles set registration=reg,vin=nullif(upper(trim(payload->>'vin')),''),make=brand,model=variant,model_year=year_value,mileage=miles,status=desired,purchase_date=nullif(payload->>'purchase_date','')::date,asking_price=case when payload ? 'asking_price' then asking else previous.asking_price end,gearbox=case when payload ? 'gearbox' then transmission else previous.gearbox end,fuel_type=case when payload ? 'fuel_type' then fuel else previous.fuel_type end,version=version+1,updated_at=now() where id=target and tenant_id=tenant;
  end if;
  return target;
end $$;

create or replace function public.save_vehicle_costs(target_vehicle uuid, purchase numeric, preparation numeric, other numeric, expected_version integer) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid; begin
  tenant := public.require_tenant();
  if not public.has_permission('costs.write') then raise exception 'Access denied' using errcode='42501'; end if;
  if purchase is null or preparation is null or other is null or least(purchase,preparation,other)<0
    or greatest(purchase,preparation,other)>9999999999.99 or purchase<>round(purchase,2) or preparation<>round(preparation,2) or other<>round(other,2) then raise exception 'Invalid money amount'; end if;
  perform 1 from public.vehicles where id=target_vehicle and tenant_id=tenant for update;
  if not found then raise exception 'Vehicle not found'; end if;
  if exists(select 1 from public.vehicle_costs where vehicle_id=target_vehicle and tenant_id=tenant) then
    update public.vehicle_costs set purchase_cost=purchase,preparation_cost=preparation,other_cost=other,version=version+1,updated_at=now() where vehicle_id=target_vehicle and tenant_id=tenant and version=expected_version;
    if not found then raise exception 'Record changed. Refresh before saving'; end if;
  else
    if expected_version<>0 then raise exception 'Record changed. Refresh before saving'; end if;
    insert into public.vehicle_costs(tenant_id,vehicle_id,purchase_cost,preparation_cost,other_cost) values(tenant,target_vehicle,purchase,preparation,other);
  end if;
end $$;

create or replace function public.import_autotrader_drafts(items jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare item jsonb; source_id text; reg text; chassis text; target uuid; added integer:=0; skipped integer:=0; tenant uuid;
begin
  tenant := public.require_tenant();
  if auth.uid() is null or not public.has_permission('stock.read') or not public.has_permission('stock.write') then raise exception 'Access denied' using errcode='42501';end if;
  if items is null or jsonb_typeof(items)<>'array' then raise exception 'Invalid import';end if;
  if jsonb_array_length(items) not between 1 and 200 then raise exception 'Import 1 to 200 vehicles';end if;
  perform pg_advisory_xact_lock(8141402);
  for item in select value from jsonb_array_elements(items) loop
    if jsonb_typeof(item)<>'object' then raise exception 'Invalid vehicle row';end if;
    source_id:=nullif(trim(item->>'stock_id'),'');reg:=nullif(upper(replace(trim(item->>'registration'),' ','')),'');chassis:=nullif(upper(trim(item->>'vin')),'');
    if source_id is null and reg is null and chassis is null then raise exception 'Import row requires a stock ID, registration or VIN';end if;
    if source_id is not null and source_id !~ '^[A-Za-z0-9_-]{1,100}$' then raise exception 'Invalid stock ID';end if;
    if exists(select 1 from public.vehicles where tenant_id=tenant and ((source_id is not null and autotrader_stock_id=source_id)
      or (reg is not null and upper(replace(registration,' ',''))=reg) or (chassis is not null and upper(vin)=chassis))) then
      skipped:=skipped+1;continue;
    end if;
    target:=public.save_vehicle(jsonb_build_object('status','draft','registration',reg,'vin',chassis,'make',item->>'make','model',item->>'model','model_year',item->>'model_year','mileage',item->>'mileage','asking_price',item->>'asking_price','gearbox',item->>'gearbox','fuel_type',item->>'fuel_type'),0);
    update public.vehicles set autotrader_stock_id=source_id where id=target and tenant_id=tenant;
    added:=added+1;
  end loop;
  insert into public.audit_logs(actor_id,action,entity,after_data,reason,tenant_id) values(auth.uid(),'import_autotrader_drafts','vehicles',jsonb_build_object('imported',added,'skipped',skipped),'Staff confirmed authorized stock CSV; draft import only',tenant);
  return jsonb_build_object('imported',added,'skipped',skipped);
end $$;

create or replace function public.save_sale_draft(payload jsonb, expected_version integer) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid; customer uuid; vehicle uuid; price numeric; discount_value numeric; fees_value numeric; existing public.sales; warranty integer; method text; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('sales.write') then raise exception 'Access denied' using errcode='42501'; end if;
  if coalesce(payload->>'warranty_months','') not in ('','3','6','12') then raise exception 'Invalid warranty duration'; end if;
  warranty:=nullif(payload->>'warranty_months','')::integer;
  method:=nullif(payload->>'payment_method','');if method is not null and method not in ('cash','card','bank_transfer') then raise exception 'Invalid invoice payment method';end if;
  target:=nullif(payload->>'id','')::uuid; customer:=(payload->>'customer_id')::uuid; vehicle:=(payload->>'vehicle_id')::uuid;
  price:=(payload->>'list_price')::numeric; discount_value:=coalesce((payload->>'discount')::numeric,0); fees_value:=coalesce((payload->>'fees')::numeric,0);
  if price is null or price<=0 or least(discount_value,fees_value)<0 or discount_value>price or price-discount_value+fees_value<=0 or price-discount_value+fees_value>9999999999.99
    or price<>round(price,2) or discount_value<>round(discount_value,2) or fees_value<>round(fees_value,2) or char_length(coalesce(payload->>'fee_description',''))>300 or (fees_value>0 and trim(coalesce(payload->>'fee_description',''))='') then raise exception 'Invalid money amount'; end if;
  if not exists(select 1 from public.customers where id=customer and tenant_id=tenant and not archived) then raise exception 'Choose an active customer'; end if;
  perform 1 from public.vehicles where id=vehicle and tenant_id=tenant and status in ('available','reserved') for update; if not found then raise exception 'Vehicle is not available'; end if;
  if target is null then
    insert into public.sales(tenant_id,customer_id,vehicle_id,sale_price,list_price,discount,fees,fee_description,warranty_months,payment_method,created_by) values(tenant,customer,vehicle,price-discount_value+fees_value,price,discount_value,fees_value,coalesce(payload->>'fee_description',''),warranty,method,auth.uid()) returning id into target;
  else
    select * into existing from public.sales where id=target and tenant_id=tenant for update;
    if not found or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
    if existing.status<>'draft' or existing.version<>expected_version then raise exception 'Draft changed. Refresh before saving'; end if;
    update public.sales set customer_id=customer,vehicle_id=vehicle,sale_price=price-discount_value+fees_value,list_price=price,discount=discount_value,fees=fees_value,fee_description=coalesce(payload->>'fee_description',''),warranty_months=warranty,payment_method=case when payload ? 'payment_method' then method else existing.payment_method end,version=version+1 where id=target and tenant_id=tenant;
  end if; return target;
end $$;

create or replace function public.issue_sale(target uuid, expected_version integer, request uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare sale public.sales; settings public.billing_settings; customer public.customers; vehicle public.vehicles; previous public.invoices; result uuid; number text; captured jsonb; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('sales.issue') or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null then raise exception 'Request key required'; end if;
  select * into previous from public.invoices where tenant_id=tenant and request_key=request;
  if found then if previous.invoice_type<>'customer' or previous.sale_id<>target then raise exception 'Idempotency key reused'; end if; return previous.id; end if;
  select * into sale from public.sales where id=target and tenant_id=tenant for update;
  if not found or sale.status<>'draft' or sale.version<>expected_version then raise exception 'Draft changed or already issued'; end if;
  if sale.sale_price<=0 or sale.sale_price<>sale.list_price-sale.discount+sale.fees then raise exception 'Invalid money amount'; end if;
  select * into settings from public.billing_settings where tenant_id=tenant and approved; if not found then raise exception 'Invoice settings are not approved'; end if;
  select * into customer from public.customers where id=sale.customer_id and tenant_id=tenant and not archived for share; if not found or coalesce(trim(customer.address),'')='' then raise exception 'Customer requires an active record and billing address'; end if;
  select * into vehicle from public.vehicles where id=sale.vehicle_id and tenant_id=tenant for update; if vehicle.status not in ('available','reserved') then raise exception 'Vehicle is not available'; end if;
  number:=public.next_invoice_number('customer');
  captured:=jsonb_build_object('company',to_jsonb(settings)-'tenant_id'-'approved'-'updated_at','customer',jsonb_build_object('full_name',customer.full_name,'address',customer.address,'email',customer.email,'phone',customer.phone),'vehicle',jsonb_build_object('registration',vehicle.registration,'vin',vehicle.vin,'make',vehicle.make,'model',vehicle.model,'model_year',vehicle.model_year,'mileage',vehicle.mileage,'gearbox',vehicle.gearbox),'payment_method',sale.payment_method,'warranty_months',sale.warranty_months,'list_price',sale.list_price,'discount',sale.discount,'fees',sale.fees,'fee_description',sale.fee_description,'total',sale.sale_price,'tax_mode','none','supply_date',(now() at time zone 'Europe/London')::date);
  update public.sales set status='issued',invoice_number=number,issued_at=now(),snapshot=captured,version=version+1 where id=target and tenant_id=tenant;
  update public.vehicles set status='sold',version=version+1,updated_at=now() where id=sale.vehicle_id and tenant_id=tenant;
  insert into public.invoices(tenant_id,sale_id,invoice_type,document_number,snapshot,total,issued_at,request_key,request_data) values(tenant,target,'customer',number,captured||jsonb_build_object('document_number',number,'invoice_type','customer','issued_at',now()),sale.sale_price,now(),request,jsonb_build_object('sale_id',target)) returning id into result;
  return result;
end $$;

create or replace function public.cancel_sale_draft(target uuid, expected_version integer) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('sales.write') or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
  update public.sales set status='void',version=version+1 where id=target and tenant_id=tenant and status='draft' and version=expected_version;
  if not found then raise exception 'Cannot cancel an issued sale or stale draft'; end if;
end $$;

create or replace function public.record_payment(target uuid, payment_amount numeric, payment_method text, payment_reference text, request uuid, refund_of uuid default null, source_finance uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare prior public.payments; original public.payments; result uuid; refunded numeric; reserved numeric; tenant uuid; begin
  tenant := public.require_tenant();
  payment_reference:=trim(coalesce(payment_reference,''));
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('payments.manage') or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null or payment_amount is null or payment_amount<=0 or payment_amount>9999999999.99 or payment_amount<>round(payment_amount,2) or payment_method not in ('bank_transfer','cash','card','finance') or payment_method is null or char_length(coalesce(payment_reference,''))>120 then raise exception 'Invalid money amount'; end if;
  if source_finance is not null and (not public.has_permission('finance.manage') or refund_of is not null or payment_method<>'finance' or trim(coalesce(payment_reference,''))='' or not exists(select 1 from public.finance_invoices where id=source_finance and tenant_id=tenant and sale_id=target and status='open')) then raise exception 'Invalid finance allocation'; end if;
  select * into prior from public.payments where tenant_id=tenant and request_key=request;
  if found then if prior.sale_id<>target or prior.amount<>payment_amount or prior.method<>payment_method or prior.reference<>coalesce(payment_reference,'') or prior.original_payment_id is distinct from refund_of or prior.finance_invoice_id is distinct from source_finance then raise exception 'Idempotency key reused'; end if;return prior.id;end if;
  perform 1 from public.sales where id=target and tenant_id=tenant and status='issued' for update;if not found then raise exception 'Sale must be issued';end if;
  if refund_of is null then
    if payment_amount>public.sale_balance(target) then raise exception 'Insufficient outstanding balance';end if;
    if source_finance is not null then
      if payment_amount>public.finance_balance(source_finance) then raise exception 'Insufficient outstanding balance';end if;
    else
      select coalesce(sum(f.total-coalesce((select sum(p.amount-coalesce((select sum(r.amount) from public.payments r where r.original_payment_id=p.id and r.kind='refund' and r.tenant_id=tenant),0)) from public.finance_settlements fs join public.payments p on p.id=fs.payment_id and p.tenant_id=tenant where fs.invoice_id=f.id and fs.tenant_id=tenant),0)),0) into reserved from public.finance_invoices f where f.sale_id=target and f.tenant_id=tenant and f.status='open';
      if payment_amount>public.sale_balance(target)-reserved then raise exception 'Use the finance settlement workflow or reconcile outstanding finance invoices';end if;
    end if;
  else
    select * into original from public.payments where id=refund_of and tenant_id=tenant and sale_id=target and kind='receipt' for update;if not found then raise exception 'Original payment not found';end if;
    select coalesce(sum(amount),0) into refunded from public.payments where original_payment_id=refund_of and tenant_id=tenant and kind='refund';if payment_amount>original.amount-refunded then raise exception 'Refund exceeds original payment';end if;
  end if;
  insert into public.payments(tenant_id,sale_id,amount,method,reference,created_by,kind,original_payment_id,request_key,finance_invoice_id) values(tenant,target,payment_amount,payment_method,coalesce(payment_reference,''),auth.uid(),case when refund_of is null then 'receipt' else 'refund' end,refund_of,request,source_finance) returning id into result;
  if source_finance is not null then insert into public.finance_settlements(tenant_id,invoice_id,payment_id) values(tenant,source_finance,result);end if;
  return result;
end $$;

create or replace function public.credit_sale(target uuid, credit_amount numeric, reason text, return_stock boolean, request uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare sale public.sales; original public.invoices; prior public.invoices; result uuid; number text; next_version integer; request_body jsonb; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('invoices.credit') or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null or credit_amount is null or credit_amount<=0 or credit_amount<>round(credit_amount,2) or char_length(trim(coalesce(reason,''))) not between 1 and 500 or return_stock is null then raise exception 'Invalid credit details'; end if;
  request_body:=jsonb_build_object('amount',credit_amount,'reason',trim(reason),'return_stock',return_stock);
  select * into prior from public.invoices where tenant_id=tenant and request_key=request;
  if found then if prior.sale_id<>target or prior.invoice_type<>'credit' or prior.request_data<>request_body then raise exception 'Idempotency key reused'; end if; return prior.id; end if;
  select * into sale from public.sales where id=target and tenant_id=tenant for update; if not found or sale.status<>'issued' then raise exception 'Sale must be issued'; end if;
  if credit_amount>sale.sale_price-sale.credited_amount then raise exception 'Credit exceeds invoice total'; end if;
  select * into original from public.invoices where tenant_id=tenant and sale_id=target and invoice_type='customer' and version=1;
  if not found or original.snapshot is null then raise exception 'Legacy invoice snapshot unavailable'; end if;
  if return_stock then
    if not public.has_permission('stock.write') or sale.credited_amount+credit_amount<>sale.sale_price then raise exception 'A full credit and stock permission are required for a return'; end if;
    if public.sale_balance(target)<>sale.sale_price-sale.credited_amount then raise exception 'Refund payments before returning stock'; end if;
    update public.vehicles set status='available',version=version+1,updated_at=now() where id=sale.vehicle_id and tenant_id=tenant;
  end if;
  number:=public.next_invoice_number('credit'); select coalesce(max(version),0)+1 into next_version from public.invoices where tenant_id=tenant and sale_id=target and invoice_type='credit';
  insert into public.invoices(tenant_id,sale_id,invoice_type,version,document_number,snapshot,total,issued_at,original_invoice_id,request_key,request_data) values(tenant,target,'credit',next_version,number,original.snapshot||jsonb_build_object('document_number',number,'invoice_type','credit','issued_at',now(),'total',credit_amount,'credit_reason',trim(reason),'original_number',original.document_number),credit_amount,now(),original.id,request,request_body) returning id into result;
  update public.sales set credited_amount=credited_amount+credit_amount,version=version+1 where id=target and tenant_id=tenant;
  return result;
end $$;

create or replace function public.set_invoice_pdf(target uuid, pdf_state text) returns void
language plpgsql security definer set search_path='' as $$
declare invoice public.invoices; tenant uuid; begin
  tenant := public.require_tenant();
  select * into invoice from public.invoices where id=target and tenant_id=tenant;
  if not found or not public.can_access_sale(invoice.sale_id) or (invoice.invoice_type='finance' and not public.has_permission('finance.manage')) then raise exception 'Access denied' using errcode='42501'; end if;
  if pdf_state not in ('ready','failed') or pdf_state is null then raise exception 'Invalid PDF status'; end if;
  update public.invoices set pdf_status=pdf_state,document_path=case when pdf_state='ready' then tenant::text||'/'||invoice.sale_id::text||'/'||target::text||'.pdf' else document_path end where id=target and tenant_id=tenant;
end $$;

create or replace function public.return_credited_vehicle(target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare sale public.sales; vehicle public.vehicles; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('invoices.credit') or not public.has_permission('stock.write') or not public.can_access_sale(target) then raise exception 'Access denied' using errcode='42501';end if;
  select * into sale from public.sales where id=target and tenant_id=tenant for update;
  if not found or sale.status<>'issued' or sale.sale_price<=0 or sale.credited_amount<>sale.sale_price or public.sale_balance(target)<>0 then raise exception 'Fully credit the sale and refund receipts before returning stock';end if;
  if exists(select 1 from public.finance_invoices f where f.sale_id=target and f.tenant_id=tenant and f.status='open') then raise exception 'Void outstanding finance invoices before returning stock';end if;
  select * into vehicle from public.vehicles where id=sale.vehicle_id and tenant_id=tenant for update;
  if exists(select 1 from public.sales s where s.tenant_id=tenant and s.vehicle_id=sale.vehicle_id and s.id<>target and (s.status='draft' or (s.status='issued' and s.credited_amount<s.sale_price))) then raise exception 'Vehicle belongs to a newer sale';end if;
  if vehicle.status='available' then return;end if;
  if vehicle.status<>'sold' then raise exception 'Vehicle is no longer sold stock';end if;
  update public.vehicles set status='available',version=version+1,updated_at=now() where id=sale.vehicle_id and tenant_id=tenant;
end $$;

create or replace function public.finance_balance(target uuid) returns numeric
language plpgsql stable security definer set search_path='' as $$
declare invoice public.finance_invoices; paid numeric; tenant uuid; begin
  tenant := public.require_tenant();
  select * into invoice from public.finance_invoices where id=target and tenant_id=tenant;
  if not found or not public.has_permission('finance.manage') or not public.can_access_sale(invoice.sale_id) then raise exception 'Access denied' using errcode='42501'; end if;
  select coalesce(sum(p.amount-coalesce((select sum(r.amount) from public.payments r where r.original_payment_id=p.id and r.kind='refund' and r.tenant_id=tenant),0)),0) into paid from public.finance_settlements fs join public.payments p on p.id=fs.payment_id and p.tenant_id=tenant where fs.invoice_id=target and fs.tenant_id=tenant;
  return invoice.total-paid;
end $$;

create or replace function public.supplier_balance(target uuid) returns numeric
language plpgsql stable security definer set search_path='' as $$
declare tenant uuid; begin
  tenant := public.require_tenant();
  if not public.can_access_supplier(target) then raise exception 'Access denied' using errcode='42501'; end if;
  return (select total-coalesce((select sum(case when p.kind='payment' then p.amount else -p.amount end) from public.supplier_payments p where p.invoice_id=target and p.tenant_id=tenant),0) from public.supplier_invoices where id=target and tenant_id=tenant);
end $$;

create or replace function public.vehicle_expense_total(target uuid) returns numeric
language plpgsql stable security definer set search_path='' as $$
declare tenant uuid; begin
  tenant := public.require_tenant();
  if not public.has_permission('costs.read') then raise exception 'Access denied' using errcode='42501'; end if;
  if not exists(select 1 from public.vehicles where id=target and tenant_id=tenant) then raise exception 'Access denied' using errcode='42501'; end if;
  return (select coalesce(sum(total),0) from public.supplier_invoices where vehicle_id=target and tenant_id=tenant and cost_treatment='additional' and status='open');
end $$;

create or replace function public.save_finance_provider(payload jsonb, expected_version integer) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid; tenant uuid; begin
  tenant := public.require_tenant();
  if not public.has_permission('finance.manage') then raise exception 'Access denied' using errcode='42501'; end if;
  if payload is null or char_length(trim(coalesce(payload->>'full_name',''))) not between 1 and 120 or char_length(trim(coalesce(payload->>'address',''))) not between 1 and 1000 or char_length(coalesce(payload->>'email',''))>254 or char_length(coalesce(payload->>'phone',''))>40 then raise exception 'Invalid provider details'; end if;
  target:=nullif(payload->>'id','')::uuid;
  if target is null then insert into public.finance_providers(tenant_id,full_name,address,email,phone) values(tenant,trim(payload->>'full_name'),trim(payload->>'address'),coalesce(payload->>'email',''),coalesce(payload->>'phone','')) returning id into target;
  else update public.finance_providers set full_name=trim(payload->>'full_name'),address=trim(payload->>'address'),email=coalesce(payload->>'email',''),phone=coalesce(payload->>'phone',''),archived=coalesce((payload->>'archived')::boolean,false),version=version+1 where id=target and tenant_id=tenant and version=expected_version; if not found then raise exception 'Record changed. Refresh before saving'; end if; end if; return target;
end $$;

create or replace function public.create_finance_invoice(target_sale uuid, target_provider uuid, invoice_amount numeric, due date, request uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare source public.invoices; provider public.finance_providers; previous public.invoices; result uuid; number text; next_version integer; reserved numeric; request_body jsonb; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('finance.manage') or not public.can_access_sale(target_sale) then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null or invoice_amount is null or invoice_amount<=0 or invoice_amount<>round(invoice_amount,2) or due is null then raise exception 'Invalid finance invoice details'; end if;
  request_body:=jsonb_build_object('provider',target_provider,'amount',invoice_amount,'due',due);
  select * into previous from public.invoices where tenant_id=tenant and request_key=request;
  if found then if previous.sale_id<>target_sale or previous.invoice_type<>'finance' or previous.request_data<>request_body then raise exception 'Idempotency key reused'; end if; return previous.id; end if;
  select * into source from public.invoices where tenant_id=tenant and sale_id=target_sale and invoice_type='customer' and version=1;
  if not found or source.snapshot is null then raise exception 'Sale must have an issued snapshot'; end if;
  select * into provider from public.finance_providers where id=target_provider and tenant_id=tenant and not archived for share; if not found then raise exception 'Choose an active finance provider'; end if;
  select coalesce(sum(public.finance_balance(id)),0) into reserved from public.finance_invoices where sale_id=target_sale and tenant_id=tenant and status='open';
  if invoice_amount>public.sale_balance(target_sale)-reserved then raise exception 'Insufficient outstanding balance'; end if;
  number:=public.next_invoice_number('finance');select coalesce(max(version),0)+1 into next_version from public.invoices where tenant_id=tenant and sale_id=target_sale and invoice_type='finance';
  insert into public.invoices(tenant_id,sale_id,invoice_type,version,document_number,total,issued_at,request_key,request_data,snapshot) values(tenant,target_sale,'finance',next_version,number,invoice_amount,now(),request,request_body,source.snapshot||jsonb_build_object('invoice_type','finance','document_number',number,'issued_at',now(),'total',invoice_amount,'provider',jsonb_build_object('full_name',provider.full_name,'address',provider.address,'email',provider.email,'phone',provider.phone),'source_number',source.document_number,'due_date',due)) returning id into result;
  insert into public.finance_invoices(tenant_id,id,sale_id,provider_id,due_date,total) values(tenant,result,target_sale,target_provider,due,invoice_amount);
  return result;
end $$;

create or replace function public.settle_finance_invoice(target uuid, settlement_amount numeric, settlement_reference text, request uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare invoice public.finance_invoices; existing public.payments; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  select * into invoice from public.finance_invoices where id=target and tenant_id=tenant for update;
  if not found or not public.has_permission('finance.manage') or not public.has_permission('payments.manage') or not public.can_access_sale(invoice.sale_id) then raise exception 'Access denied' using errcode='42501';end if;
  select p.* into existing from public.finance_settlements f join public.payments p on p.id=f.payment_id and p.tenant_id=tenant where f.invoice_id=target and f.tenant_id=tenant and p.request_key=request;
  if found then if existing.amount<>settlement_amount or existing.reference<>trim(coalesce(settlement_reference,'')) then raise exception 'Idempotency key reused';end if;return existing.id;end if;
  if char_length(trim(coalesce(settlement_reference,''))) not between 1 and 120 then raise exception 'Settlement reference required';end if;
  return public.record_payment(invoice.sale_id,settlement_amount,'finance',trim(settlement_reference),request,null,target);
end $$;

create or replace function public.create_supplier_invoice(payload jsonb, request uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare result uuid; previous public.supplier_invoices; amount numeric; vehicle uuid; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('finance.manage') then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null or payload is null then raise exception 'Invalid supplier invoice'; end if;
  select * into previous from public.supplier_invoices where tenant_id=tenant and request_key=request;
  if found then if not public.can_access_supplier(previous.id) or previous.request_data<>payload then raise exception 'Idempotency key reused'; end if;return previous.id;end if;
  amount:=(payload->>'total')::numeric;vehicle:=nullif(payload->>'vehicle_id','')::uuid;
  if amount is null or amount<=0 or amount>9999999999.99 or amount<>round(amount,2) or char_length(trim(coalesce(payload->>'supplier_name',''))) not between 1 and 120 or char_length(trim(coalesce(payload->>'supplier_reference',''))) not between 1 and 120 or char_length(trim(coalesce(payload->>'description',''))) not between 1 and 1000 or char_length(coalesce(payload->>'supplier_address',''))>1000 or nullif(payload->>'invoice_date','') is null or nullif(payload->>'due_date','') is null then raise exception 'Invalid supplier invoice'; end if;
  if vehicle is not null and not public.has_permission('costs.write') then raise exception 'Access denied' using errcode='42501'; end if;
  if vehicle is not null and not exists(select 1 from public.vehicles where id=vehicle and tenant_id=tenant) then raise exception 'Vehicle not found'; end if;
  insert into public.supplier_invoices(tenant_id,supplier_name,supplier_address,supplier_reference,total,invoice_date,due_date,description,vehicle_id,cost_treatment,request_key,request_data) values(tenant,trim(payload->>'supplier_name'),coalesce(payload->>'supplier_address',''),trim(payload->>'supplier_reference'),amount,(payload->>'invoice_date')::date,(payload->>'due_date')::date,trim(payload->>'description'),vehicle,payload->>'cost_treatment',request,payload) returning id into result;return result;
end $$;

create or replace function public.record_supplier_payment(target uuid, payment_amount numeric, payment_method text, payment_reference text, request uuid, refund_of uuid default null) returns uuid
language plpgsql security definer set search_path='' as $$
declare previous public.supplier_payments; original public.supplier_payments; result uuid; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('payments.manage') or not public.can_access_supplier(target) then raise exception 'Access denied' using errcode='42501'; end if;
  if request is null or payment_amount is null or payment_amount<=0 or payment_amount<>round(payment_amount,2) or payment_method not in ('bank_transfer','cash','card') or payment_method is null or char_length(coalesce(payment_reference,''))>120 then raise exception 'Invalid money amount'; end if;
  select * into previous from public.supplier_payments where tenant_id=tenant and request_key=request;
  if found then if previous.invoice_id<>target or previous.amount<>payment_amount or previous.method<>payment_method or previous.reference<>coalesce(payment_reference,'') or previous.original_payment_id is distinct from refund_of then raise exception 'Idempotency key reused'; end if;return previous.id;end if;
  perform 1 from public.supplier_invoices where id=target and tenant_id=tenant and status='open' for update; if not found then raise exception 'Invoice is void'; end if;
  if refund_of is null then if payment_amount>public.supplier_balance(target) then raise exception 'Insufficient outstanding balance'; end if;
  else select * into original from public.supplier_payments where id=refund_of and tenant_id=tenant and invoice_id=target and kind='payment';if not found or payment_amount>original.amount-coalesce((select sum(amount) from public.supplier_payments where original_payment_id=refund_of and tenant_id=tenant),0) then raise exception 'Refund exceeds original payment';end if;end if;
  insert into public.supplier_payments(tenant_id,invoice_id,amount,method,reference,kind,original_payment_id,request_key,created_by) values(tenant,target,payment_amount,payment_method,coalesce(payment_reference,''),case when refund_of is null then 'payment' else 'refund' end,refund_of,request,auth.uid()) returning id into result;return result;
end $$;

create or replace function public.void_financial_invoice(target uuid, invoice_kind text, reason text) returns void
language plpgsql security definer set search_path='' as $$
declare finance public.finance_invoices; tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141402);
  if not public.has_permission('finance.manage') or char_length(trim(coalesce(reason,''))) not between 1 and 500 then raise exception 'Access denied or missing reason';end if;
  if invoice_kind='finance' then select * into finance from public.finance_invoices where id=target and tenant_id=tenant for update;if not found or not public.can_access_sale(finance.sale_id) or public.finance_balance(target)<>finance.total then raise exception 'Refund payments before voiding the invoice';end if;update public.finance_invoices set status='void',void_reason=trim(reason) where id=target and tenant_id=tenant;
  elsif invoice_kind='supplier' then if not public.can_access_supplier(target) or public.supplier_balance(target)<>(select total from public.supplier_invoices where id=target and tenant_id=tenant) then raise exception 'Refund payments before voiding the invoice';end if;update public.supplier_invoices set status='void',void_reason=trim(reason) where id=target and tenant_id=tenant;
  else raise exception 'Unknown invoice kind';end if;
end $$;

create or replace function public.guard_finance_credit() returns trigger
language plpgsql security definer set search_path='' as $$
declare reserved numeric; paid numeric; begin
  if new.credited_amount<=old.credited_amount then return new;end if;
  select coalesce(sum(case when kind='receipt' then amount else -amount end),0) into paid from public.payments where sale_id=new.id and tenant_id=new.tenant_id;
  select coalesce(sum(f.total-coalesce((select sum(p.amount-coalesce((select sum(r.amount) from public.payments r where r.original_payment_id=p.id and r.kind='refund' and r.tenant_id=new.tenant_id),0)) from public.finance_settlements fs join public.payments p on p.id=fs.payment_id and p.tenant_id=new.tenant_id where fs.invoice_id=f.id and fs.tenant_id=new.tenant_id),0)),0) into reserved from public.finance_invoices f where f.sale_id=new.id and f.tenant_id=new.tenant_id and f.status='open';
  if reserved>greatest(new.sale_price-new.credited_amount-paid,0) then raise exception 'Void or reconcile outstanding finance invoices before issuing this credit';end if;return new;
end $$;

create or replace function public.set_staff_access(target_id uuid, target_name text, target_role text, target_active boolean) returns void
language plpgsql security definer set search_path='' as $$
declare previous public.tenant_memberships; tenant uuid; actor_role text; mapped text; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141401);
  if not public.has_permission('users.manage') then raise exception 'Access denied' using errcode='42501'; end if;
  if target_id=auth.uid() then raise exception 'Ask another administrator to change your own access'; end if;
  if target_name is null or char_length(trim(target_name)) not between 1 and 120 or target_active is null then raise exception 'Invalid staff details'; end if;
  mapped := case target_role when 'sales' then 'salesperson' else target_role end;
  if not exists(select 1 from public.profiles where id=target_id) then raise exception 'Staff account not found'; end if;
  if not exists(select 1 from public.roles where key=mapped and (tenant_id is null or tenant_id=tenant)) then raise exception 'Unknown role'; end if;
  select * into previous from public.tenant_memberships where user_id=target_id and tenant_id=tenant for update;
  select role into actor_role from public.tenant_memberships where user_id=auth.uid() and tenant_id=tenant and active;
  if actor_role is null or actor_role not in ('owner','admin') then
    if coalesce(previous.role,'') in ('owner','admin') or mapped in ('owner','admin') or exists(
      select 1 from public.role_permissions where role_key=mapped and not public.has_permission(permission_key)
    ) then raise exception 'Cannot grant elevated access' using errcode='42501'; end if;
  end if;
  if actor_role <> 'owner' and (mapped='owner' or coalesce(previous.role,'')='owner') then
    raise exception 'Cannot grant elevated access' using errcode='42501';
  end if;
  if coalesce(previous.role,'')='owner' and previous.active and (mapped<>'owner' or not target_active)
    and (select count(*) from public.tenant_memberships where tenant_id=tenant and role='owner' and active)<=1 then
    raise exception 'Keep at least one active administrator';
  end if;
  update public.profiles set full_name=trim(target_name), updated_at=now() where id=target_id;
  insert into public.tenant_memberships(user_id,tenant_id,role,active) values(target_id,tenant,mapped,target_active)
  on conflict (user_id,tenant_id) do update set role=excluded.role, active=excluded.active, updated_at=now();
  if target_active then
    insert into public.user_active_tenants(user_id,tenant_id) values(target_id,tenant)
    on conflict (user_id) do nothing;
  end if;
end $$;

create or replace function public.create_staff_role(role_key text, role_name text) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141401);
  if not public.has_permission('roles.manage') then raise exception 'Access denied' using errcode='42501'; end if;
  if role_key is null or role_name is null then raise exception 'Invalid role'; end if;
  insert into public.roles(key,name,tenant_id) values(role_key,trim(role_name),tenant);
end $$;

create or replace function public.set_role_permissions(target_role text, requested_permissions text[]) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid; actor_role text; role_tenant uuid; begin
  tenant := public.require_tenant();
  perform pg_advisory_xact_lock(8141401);
  if not public.has_permission('roles.manage') then raise exception 'Access denied' using errcode='42501'; end if;
  select tenant_id into role_tenant from public.roles where key=target_role;
  if not found or requested_permissions is null then raise exception 'Invalid role'; end if;
  if role_tenant is null and not public.is_platform_admin() then
    raise exception 'System role templates can only be changed by a platform administrator';
  end if;
  if role_tenant is not null and role_tenant<>tenant then raise exception 'Invalid role'; end if;
  if exists(select 1 from unnest(requested_permissions) x where x is null or not exists(select 1 from public.permissions where key=x)) then raise exception 'Unknown permission'; end if;
  if target_role in ('admin','owner') and not requested_permissions @> array['users.manage','roles.manage','audit.read']::text[] then raise exception 'Administrator access controls cannot be removed'; end if;
  select role into actor_role from public.tenant_memberships where user_id=auth.uid() and tenant_id=tenant and active;
  if actor_role is null or actor_role not in ('owner','admin') then
    if target_role in ('admin','owner') or target_role=actor_role or exists(
      select 1 from unnest(requested_permissions) x where not public.has_permission(x)
    ) then raise exception 'Cannot grant elevated access' using errcode='42501'; end if;
  end if;
  delete from public.role_permissions where role_key=target_role;
  insert into public.role_permissions select target_role,x from (select distinct unnest(requested_permissions) x) permissions;
end $$;

create or replace function public.create_customer_request(recipient_value text, channel_value text, token_digest text, code_digest text) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid; tenant uuid;
begin
 tenant := public.require_tenant();
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 if char_length(trim(coalesce(recipient_value,''))) not between 5 and 254 or channel_value not in ('email','phone') then raise exception 'Invalid recipient'; end if;
 perform pg_advisory_xact_lock(8141401);
 perform pg_advisory_xact_lock(8141403);
 if (select count(*) from public.customer_detail_requests where tenant_id=tenant and created_at>now()-interval '1 day')>=100 then raise exception 'Daily request limit reached'; end if;
 insert into public.customer_detail_requests(tenant_id,recipient,channel,token_hash,code_hash,created_by)
 values(tenant,trim(recipient_value),channel_value,token_digest,code_digest,auth.uid()) returning id into target;
 insert into public.audit_logs(actor_id,action,entity,entity_id,tenant_id) values(auth.uid(),'request_created','customer_detail_requests',target,tenant);
 return target;
end $$;

create or replace function public.replace_customer_request(target uuid, token_digest text, code_digest text) returns void
language plpgsql security definer set search_path='' as $$
declare tenant uuid;
begin
 tenant := public.require_tenant();
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 update public.customer_detail_requests set token_hash=token_digest,code_hash=code_digest,failed_attempts=0,expires_at=now()+interval '48 hours' where id=target and tenant_id=tenant and status='pending';
 if not found then raise exception 'Request is closed'; end if;
 insert into public.audit_logs(actor_id,action,entity,entity_id,tenant_id) values(auth.uid(),'request_replaced','customer_detail_requests',target,tenant);
end $$;

create or replace function public.verify_customer_request(token_digest text, code_digest text) returns boolean
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 select * into item from public.customer_detail_requests where token_hash=token_digest for update;
 if not found or item.status<>'pending' or item.expires_at<=now() or item.failed_attempts>=10 then return false; end if;
 if item.code_hash is distinct from code_digest then
   update public.customer_detail_requests set failed_attempts=failed_attempts+1 where id=item.id and tenant_id=item.tenant_id;return false;
 end if;
 return true;
end $$;

create or replace function public.begin_customer_request_submission(token_digest text, code_digest text, submission uuid, details jsonb, file_list jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests; file jsonb; paths jsonb:='[]'::jsonb; seen text[]:='{}';
begin
 if not public.verify_customer_request(token_digest,code_digest) then return null; end if;
 select * into item from public.customer_detail_requests where token_hash=token_digest for update;
 if submission is null or jsonb_typeof(details) is distinct from 'object' or char_length(trim(coalesce(details->>'full_name',''))) not between 1 and 120
 or char_length(coalesce(details->>'email',''))>254 or char_length(coalesce(details->>'phone',''))>40
 or char_length(trim(coalesce(details->>'address',''))) not between 5 and 1000
 or (coalesce(details->>'email','')='' and coalesce(details->>'phone','')='') then raise exception 'Invalid customer details'; end if;
 if jsonb_typeof(file_list) is distinct from 'array' or jsonb_array_length(file_list)>2 then raise exception 'Invalid files'; end if;
 for file in select value from jsonb_array_elements(file_list) loop
   if (file->>'id') is null or (file->>'side') is null or (file->>'extension') is null
   or (file->>'side') not in ('front','back') or (file->>'extension') not in ('jpg','png','webp') or file->>'side'=any(seen) then raise exception 'Invalid file'; end if;
   seen:=array_append(seen,file->>'side');
   paths:=paths||jsonb_build_array(jsonb_build_object('id',(file->>'id')::uuid,'side',file->>'side','path',item.tenant_id::text||'/'||item.new_customer_id::text||'/'||(file->>'id')::uuid::text||'.'||(file->>'extension')));
 end loop;
 update public.customer_detail_requests set status='uploading',submission_id=submission,upload_started_at=now(),
 candidate=jsonb_build_object('full_name',trim(details->>'full_name'),'email',trim(coalesce(details->>'email','')),'phone',trim(coalesce(details->>'phone','')),'address',trim(details->>'address')),assets=paths where id=item.id and tenant_id=item.tenant_id;
 return paths;
end $$;

create or replace function public.finish_customer_request_submission(submission uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 select * into item from public.customer_detail_requests where submission_id=submission for update;
 if not found then return false; end if;
 if item.status='submitted' then return true; end if;
 if item.status<>'uploading' then return false; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) where not exists(
   select 1 from storage.objects o where o.bucket_id='customer-licences' and o.name=a.value->>'path')) then return false; end if;
 update public.customer_detail_requests set status='submitted',submitted_at=now() where id=item.id and tenant_id=item.tenant_id;
 insert into public.audit_logs(action,entity,entity_id,tenant_id) values('request_submitted','customer_detail_requests',item.id,item.tenant_id);
 return true;
end $$;

create or replace function public.approve_customer_request(target uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests; asset jsonb; tenant uuid;
begin
 tenant := public.require_tenant();
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target and tenant_id=tenant for update;
 if not found then raise exception 'Request not found'; end if;
 if item.status='approved' then return item.approved_customer_id; end if;
 if item.status<>'submitted' then raise exception 'Submission is not ready'; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) where not exists(
   select 1 from storage.objects o where o.bucket_id='customer-licences' and o.name=a.value->>'path')) then raise exception 'Images unavailable'; end if;
 insert into public.customers(id,tenant_id,full_name,email,phone,address) values(item.new_customer_id,tenant,item.candidate->>'full_name',nullif(item.candidate->>'email',''),nullif(item.candidate->>'phone',''),item.candidate->>'address');
 for asset in select value from jsonb_array_elements(item.assets) loop
   insert into public.customer_licence_images(id,tenant_id,customer_id,side,path,ready) values((asset->>'id')::uuid,tenant,item.new_customer_id,asset->>'side',asset->>'path',true);
 end loop;
 update public.customer_detail_requests set status='approved',approved_customer_id=item.new_customer_id,candidate='{}',assets='[]',recipient='' where id=target and tenant_id=tenant;
 insert into public.audit_logs(actor_id,action,entity,entity_id,tenant_id) values(auth.uid(),'request_approved','customer_detail_requests',target,tenant);
 return item.new_customer_id;
end $$;

create or replace function public.close_customer_request(target uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests; tenant uuid;
begin
 tenant := public.require_tenant();
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target and tenant_id=tenant for update;
 if not found or item.status='approved' then raise exception 'Cannot close this request'; end if;
 if item.status='uploading' and item.upload_started_at>now()-interval '10 minutes' then raise exception 'Upload in progress. Retry removal after ten minutes'; end if;
 update public.customer_detail_requests set status='closing' where id=target and tenant_id=tenant;
 return item.assets;
end $$;

create or replace function public.finish_customer_request_cleanup(target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests; tenant uuid;
begin
 tenant := public.require_tenant();
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target and tenant_id=tenant and status='closing' for update;
 if not found then raise exception 'Close the request first'; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) join storage.objects o on o.bucket_id='customer-licences' and o.name=a.value->>'path') then raise exception 'Remove request objects through Storage before cleanup'; end if;
 update public.customer_detail_requests set status='discarded',candidate='{}',assets='[]',recipient='' where id=target and tenant_id=tenant and status='closing';
 if not found then raise exception 'Close the request first'; end if;
 insert into public.audit_logs(actor_id,action,entity,entity_id,tenant_id) values(auth.uid(),'request_removed','customer_detail_requests',target,tenant);
end $$;

create or replace function public.sales_profit_report(start_date date, end_date date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb; profit_allowed boolean; outstanding numeric; refundable numeric; tenant uuid;
begin
  tenant := public.require_tenant();
  if auth.uid() is null or not public.has_permission('reports.sales') then raise exception 'Access denied' using errcode='42501'; end if;
  if start_date is null or end_date is null or start_date>end_date or end_date-start_date>3660
    or start_date<date '2000-01-01' or end_date>date '2100-12-31' then raise exception 'Invalid report date range'; end if;
  profit_allowed:=public.has_permission('reports.profit') and public.has_permission('costs.read');
  with balances as (
    select s.sale_price-s.credited_amount-coalesce(p.paid,0) balance
    from public.sales s left join (select sale_id,sum(case when kind='receipt' then amount else -amount end) paid from public.payments where tenant_id=tenant group by sale_id) p on p.sale_id=s.id
    where s.tenant_id=tenant and s.status='issued'
  ) select coalesce(sum(greatest(balance,0)),0),coalesce(sum(greatest(-balance,0)),0) into outstanding,refundable from balances;
  with issued as (
    select s.*, (s.issued_at at time zone 'Europe/London')::date event_date
    from public.sales s where s.tenant_id=tenant and s.status='issued' and s.issued_at is not null
  ), costs as (
    select s.id, c.vehicle_id is null missing,
      coalesce(c.purchase_cost+c.preparation_cost+c.other_cost,0)+coalesce(e.extra,0) cost
    from issued s left join public.vehicle_costs c on c.vehicle_id=s.vehicle_id and c.tenant_id=tenant
    left join (select vehicle_id,sum(total) extra from public.supplier_invoices where tenant_id=tenant and status='open' and cost_treatment='additional' group by vehicle_id) e on e.vehicle_id=s.vehicle_id
    where profit_allowed
  ), events as (
    select s.event_date,1::bigint sales_count,s.sale_price gross,0::numeric credits,0::numeric cash,
      coalesce(c.cost,0) cost,case when c.missing then 1 else 0 end missing,0::numeric overhead
    from issued s left join costs c on c.id=s.id
    union all
    select (i.issued_at at time zone 'Europe/London')::date,0,0,i.total,0,0,0,0
      from public.invoices i where i.tenant_id=tenant and i.invoice_type='credit'
    union all
    select (p.received_at at time zone 'Europe/London')::date,0,0,0,case when p.kind='receipt' then p.amount else -p.amount end,0,0,0 from public.payments p where p.tenant_id=tenant
    union all
    select (x.last_credit at time zone 'Europe/London')::date,0,0,0,0,-c.cost,case when c.missing then 1 else 0 end,0
      from issued s join costs c on c.id=s.id
      join (select sale_id,max(issued_at) last_credit from public.invoices where tenant_id=tenant and invoice_type='credit' group by sale_id) x on x.sale_id=s.id
      where s.sale_price>0 and s.credited_amount=s.sale_price
    union all
    select invoice_date,0,0,0,0,0,0,total from public.supplier_invoices where tenant_id=tenant and profit_allowed and status='open' and cost_treatment='overhead'
  ), monthly as (
    select date_trunc('month',event_date)::date as period_start,sum(sales_count) sales_count,sum(gross) gross,sum(credits) credits,sum(cash) cash,sum(cost) cost,sum(missing) missing,sum(overhead) overhead
    from events where event_date between start_date and end_date group by 1
  ), periods as (
    select d::date as period_start,coalesce(m.sales_count,0) sales_count,coalesce(m.gross,0) gross,coalesce(m.credits,0) credits,coalesce(m.cash,0) cash,
      coalesce(m.cost,0) cost,coalesce(m.missing,0) missing,coalesce(m.overhead,0) overhead
    from generate_series(date_trunc('month',start_date::timestamp),date_trunc('month',end_date::timestamp),interval '1 month') d left join monthly m on m.period_start=d::date
  ) select jsonb_build_object('generated_at',now(),'start_date',start_date,'end_date',end_date,'profit_allowed',profit_allowed,
    'outstanding',outstanding,'refundable',refundable,'undated_sales',(select count(*) from public.sales where tenant_id=tenant and status='issued' and issued_at is null),
    'summary',jsonb_build_object('sales_count',sum(sales_count),'gross',sum(gross),'credits',sum(credits),'revenue',sum(gross-credits),'cash',sum(cash)) ||
      case when profit_allowed then jsonb_build_object('cost',sum(cost),'overhead',sum(overhead),'missing_costs',sum(missing),
      'profit',case when exists(select 1 from periods where missing<>0) then null else sum(gross-credits-cost-overhead) end) else '{}'::jsonb end,
    'months',jsonb_agg(jsonb_build_object('month',period_start,'sales_count',sales_count,'gross',gross,'credits',credits,'revenue',gross-credits,'cash',cash) ||
      case when profit_allowed then jsonb_build_object('cost',cost,'overhead',overhead,'missing_costs',abs(missing),'profit',case when missing<>0 then null else gross-credits-cost-overhead end) else '{}'::jsonb end order by period_start)) into result from periods;
  return result;
end $$;

-- Tenant-scoped reset. Dual gates remain: env flag in the app and this DB switch.
drop index if exists public.one_pending_test_reset;
create unique index one_pending_test_reset on public.test_reset_jobs(tenant_id) where completed_at is null;

create or replace function public.guard_customer_request_reset() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.customer_detail_requests where tenant_id=new.tenant_id and status not in ('approved','discarded')) then
   raise exception 'Close and remove all customer detail requests before resetting test data';
 end if;
 return new;
end $$;

create or replace function public.begin_test_data_reset(actor uuid, request uuid, confirmation text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare job public.test_reset_jobs; totals jsonb; files jsonb; tenant uuid;
begin
  perform pg_advisory_xact_lock(8141401);
  perform pg_advisory_xact_lock(8141402);
  select coalesce(
    (select u.tenant_id from public.user_active_tenants u where u.user_id=actor),
    (select m.tenant_id from public.tenant_memberships m where m.user_id=actor and m.active limit 1)
  ) into tenant;
  if tenant is null or not exists(select 1 from public.tenant_memberships where user_id=actor and tenant_id=tenant and active and role in ('owner','admin')) then
    raise exception 'Administrator access required' using errcode='42501';
  end if;
  if confirmation is distinct from 'RESET TEST DATA' or request is null then raise exception 'Type RESET TEST DATA exactly'; end if;
  if not exists(select 1 from public.test_reset_control where id=1 and enabled) then raise exception 'Test reset is disabled for this database'; end if;
  select * into job from public.test_reset_jobs where id=request;
  if found then return to_jsonb(job); end if;
  select * into job from public.test_reset_jobs where tenant_id=tenant and completed_at is null;
  if found then return to_jsonb(job); end if;
  lock table public.finance_settlements,public.payments,public.finance_invoices,public.invoices,
    public.sales,public.supplier_documents,public.supplier_payments,public.supplier_invoices,
    public.customer_licence_images,public.vehicle_photos,public.vehicle_costs,public.vehicles,public.customers,public.finance_providers,
    public.audit_logs in share row exclusive mode;
  select jsonb_build_object('customers',(select count(*) from public.customers where tenant_id=tenant),
    'vehicles',(select count(*) from public.vehicles where tenant_id=tenant),'sales',(select count(*) from public.sales where tenant_id=tenant),
    'invoices',(select count(*) from public.invoices where tenant_id=tenant),'payments',(select count(*) from public.payments where tenant_id=tenant),
    'supplier_invoices',(select count(*) from public.supplier_invoices where tenant_id=tenant),
    'supplier_payments',(select count(*) from public.supplier_payments where tenant_id=tenant),
    'finance_providers',(select count(*) from public.finance_providers where tenant_id=tenant)) into totals;
  select coalesce(jsonb_agg(jsonb_build_object('bucket',bucket,'path',path)),'[]'::jsonb) into files
  from (
    select bucket_id as bucket,name as path from storage.objects
      where bucket_id in ('invoice-pdfs','vehicle-photos','supplier-documents','customer-licences')
        and name like tenant::text || '/%'
    union select 'invoice-pdfs', tenant::text||'/'||sale_id::text||'/'||id::text||'.pdf' from public.invoices where tenant_id=tenant
    union select 'vehicle-photos',path from public.vehicle_photos where tenant_id=tenant
    union select 'supplier-documents',path from public.supplier_documents where tenant_id=tenant
    union select 'customer-licences',path from public.customer_licence_images where tenant_id=tenant
  ) asset;
  insert into public.test_reset_jobs(id,actor_id,counts,assets,tenant_id) values(request,actor,totals,files,tenant) returning * into job;
  perform set_config('hydra.test_reset_job',request::text,true);
  delete from public.finance_settlements where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.payments where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.finance_invoices where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.invoices where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.sales where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.supplier_documents where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.supplier_payments where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.supplier_invoices where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.customer_licence_images where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.vehicle_photos where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.vehicle_costs where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.vehicles where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.customers where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  delete from public.finance_providers where tenant_id=tenant and exists(select 1 from public.test_reset_jobs r where r.id=request and r.actor_id=actor and r.completed_at is null);
  perform set_config('hydra.test_reset_job','',true);
  delete from public.audit_logs where tenant_id=tenant and entity in ('finance_settlements','payments','finance_invoices','invoices',
    'sales','supplier_documents','supplier_payments','supplier_invoices','vehicle_photos','vehicle_costs',
    'vehicles','customers','finance_providers','customer_licence_images');
  insert into public.audit_logs(actor_id,action,entity,entity_id,after_data,reason,tenant_id)
    values(actor,'reset_started','test_reset_jobs',request,totals,'Administrator confirmed RESET TEST DATA',tenant);
  return to_jsonb(job);
end $$;

create or replace function public.complete_test_data_reset(actor uuid, target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare job public.test_reset_jobs;
begin
  perform pg_advisory_xact_lock(8141402);
  select * into job from public.test_reset_jobs where id=target for update;
  if not found then raise exception 'Reset job not found'; end if;
  if not exists(select 1 from public.tenant_memberships where user_id=actor and tenant_id=job.tenant_id and active and role in ('owner','admin')) then
    raise exception 'Administrator access required' using errcode='42501'; end if;
  if job.completed_at is not null then return; end if;
  if exists(select 1 from storage.objects o join jsonb_array_elements(job.assets) a
    on o.bucket_id=a->>'bucket' and o.name=a->>'path') then raise exception 'Uploaded files still need cleanup'; end if;
  update public.test_reset_jobs set assets='[]'::jsonb,completed_at=now() where id=target;
  insert into public.audit_logs(actor_id,action,entity,entity_id,after_data,reason,tenant_id)
    values(actor,'reset_completed','test_reset_jobs',target,job.counts,'Test business records and uploaded files cleared',job.tenant_id);
end $$;

-- Future self-service signup calls this from a trusted server. No UI in this phase.
create function public.provision_tenant(tenant_name text, tenant_slug text, owner_id uuid, invoice_prefix text default 'MX') returns uuid
language plpgsql security definer set search_path='' as $$
declare tenant uuid; prefix text;
begin
  if tenant_name is null or char_length(trim(tenant_name)) not between 1 and 120 then raise exception 'Invalid tenant name'; end if;
  if tenant_slug is null or tenant_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then raise exception 'Invalid tenant slug'; end if;
  if owner_id is null or not exists(select 1 from public.profiles where id=owner_id) then raise exception 'Owner account not found'; end if;
  prefix := upper(coalesce(nullif(trim(invoice_prefix),''),'MX'));
  if prefix !~ '^[A-Z0-9]{2,6}$' then raise exception 'Invalid invoice prefix'; end if;
  insert into public.tenants(name,slug,status,invoice_prefix) values(trim(tenant_name),tenant_slug,'pending',prefix) returning id into tenant;
  insert into public.tenant_memberships(user_id,tenant_id,role,active) values(owner_id,tenant,'owner',true);
  insert into public.user_active_tenants(user_id,tenant_id) values(owner_id,tenant) on conflict (user_id) do nothing;
  insert into public.invoice_sequences(tenant_id,kind) values(tenant,'customer'),(tenant,'credit'),(tenant,'finance');
  insert into public.billing_settings(tenant_id,company_name,address,registration_number,terms,sale_terms,approved)
    values(tenant,trim(tenant_name),'Address to be confirmed','PENDING','Confirm invoice terms before issuing documents.','TERMS & CONDITIONS OF SALE'||chr(10)||'Confirm these terms before issuing invoices.',false);
  insert into public.audit_logs(actor_id,action,entity,entity_id,tenant_id,reason)
    values(owner_id,'provision','tenants',tenant,tenant,'Tenant provisioned');
  return tenant;
end $$;

revoke all on function public.provision_tenant(text,text,uuid,text) from public, anon, authenticated;
grant execute on function public.provision_tenant(text,text,uuid,text) to service_role;

-- Tighten helper execution: RLS helpers stay authenticated-only.
revoke all on function public.can_access_sale(uuid), public.can_access_supplier(uuid), public.sale_balance(uuid),
  public.finance_balance(uuid), public.supplier_balance(uuid), public.vehicle_expense_total(uuid) from public, anon;
grant execute on function public.can_access_sale(uuid), public.can_access_supplier(uuid), public.sale_balance(uuid),
  public.finance_balance(uuid), public.supplier_balance(uuid), public.vehicle_expense_total(uuid) to authenticated;

revoke all on function public.next_invoice_number(text), public.audit_access_change(), public.guard_finance_credit(),
  public.guard_customer_request_reset() from public, anon, authenticated;

commit;
