begin;
create table public.customer_detail_requests(
 id uuid primary key default gen_random_uuid(),
 token_hash text not null unique check(token_hash ~ '^[a-f0-9]{64}$'),
 code_hash text not null check(code_hash ~ '^[a-f0-9]{64}$'),
 recipient text not null check(char_length(recipient)<=254),
 channel text not null check(channel in ('email','phone')),
 status text not null default 'pending' check(status in ('pending','uploading','submitted','approved','closing','discarded')),
 expires_at timestamptz not null default now()+interval '48 hours',
 created_at timestamptz not null default now(),
 created_by uuid not null references public.profiles(id),
 failed_attempts integer not null default 0 check(failed_attempts between 0 and 10),
 new_customer_id uuid not null unique default gen_random_uuid(),
 submission_id uuid unique,
 upload_started_at timestamptz,
 submitted_at timestamptz,
 approved_customer_id uuid references public.customers(id) on delete set null,
 candidate jsonb not null default '{}'::jsonb,
 assets jsonb not null default '[]'::jsonb
);
create index customer_requests_created on public.customer_detail_requests(created_at desc);
alter table public.customer_detail_requests enable row level security;
revoke all on public.customer_detail_requests from public,anon,authenticated;
-- Hashes and submission claims are deliberately excluded from staff API reads.
grant select(id,recipient,channel,status,expires_at,created_at,submitted_at,approved_customer_id,candidate,assets) on public.customer_detail_requests to authenticated;
grant all on public.customer_detail_requests to service_role;
create policy customer_requests_read on public.customer_detail_requests for select to authenticated using(
 public.has_permission('customers.read') and public.has_permission('customers.write')
 and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage'));

create function public.create_customer_request(recipient_value text,channel_value text,token_digest text,code_digest text) returns uuid
language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 if char_length(trim(coalesce(recipient_value,''))) not between 5 and 254 or channel_value not in ('email','phone') then raise exception 'Invalid recipient'; end if;
 perform pg_advisory_xact_lock(8141401);
 perform pg_advisory_xact_lock(8141403);
 if (select count(*) from public.customer_detail_requests where created_at>now()-interval '1 day')>=100 then raise exception 'Daily request limit reached'; end if;
 insert into public.customer_detail_requests(recipient,channel,token_hash,code_hash,created_by)
 values(trim(recipient_value),channel_value,token_digest,code_digest,auth.uid()) returning id into target;
 insert into public.audit_logs(actor_id,action,entity,entity_id) values(auth.uid(),'request_created','customer_detail_requests',target);
 return target;
end $$;

create function public.replace_customer_request(target uuid,token_digest text,code_digest text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 update public.customer_detail_requests set token_hash=token_digest,code_hash=code_digest,failed_attempts=0,expires_at=now()+interval '48 hours' where id=target and status='pending';
 if not found then raise exception 'Request is closed'; end if;
 insert into public.audit_logs(actor_id,action,entity,entity_id) values(auth.uid(),'request_replaced','customer_detail_requests',target);
end $$;

-- Only trusted application routes may call these methods. Invalid code attempts
-- return false rather than raising, so the lockout counter commits durably.
create function public.verify_customer_request(token_digest text,code_digest text) returns boolean
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 select * into item from public.customer_detail_requests where token_hash=token_digest for update;
 if not found or item.status<>'pending' or item.expires_at<=now() or item.failed_attempts>=10 then return false; end if;
 if item.code_hash is distinct from code_digest then
   update public.customer_detail_requests set failed_attempts=failed_attempts+1 where id=item.id;return false;
 end if;
 return true;
end $$;

create function public.begin_customer_request_submission(token_digest text,code_digest text,submission uuid,details jsonb,file_list jsonb) returns jsonb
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
   paths:=paths||jsonb_build_array(jsonb_build_object('id',(file->>'id')::uuid,'side',file->>'side','path',item.new_customer_id::text||'/'||(file->>'id')::uuid::text||'.'||(file->>'extension')));
 end loop;
 update public.customer_detail_requests set status='uploading',submission_id=submission,upload_started_at=now(),
 candidate=jsonb_build_object('full_name',trim(details->>'full_name'),'email',trim(coalesce(details->>'email','')),'phone',trim(coalesce(details->>'phone','')),'address',trim(details->>'address')),assets=paths where id=item.id;
 return paths;
end $$;

create function public.finish_customer_request_submission(submission uuid) returns boolean
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 select * into item from public.customer_detail_requests where submission_id=submission for update;
 if not found then return false; end if;
 if item.status='submitted' then return true; end if;
 if item.status<>'uploading' then return false; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) where not exists(
   select 1 from storage.objects o where o.bucket_id='customer-licences' and o.name=a.value->>'path')) then return false; end if;
 update public.customer_detail_requests set status='submitted',submitted_at=now() where id=item.id;
 insert into public.audit_logs(action,entity,entity_id) values('request_submitted','customer_detail_requests',item.id);
 return true;
end $$;

create function public.approve_customer_request(target uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests; asset jsonb;
begin
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target for update;
 if not found then raise exception 'Request not found'; end if;
 if item.status='approved' then return item.approved_customer_id; end if;
 if item.status<>'submitted' then raise exception 'Submission is not ready'; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) where not exists(
   select 1 from storage.objects o where o.bucket_id='customer-licences' and o.name=a.value->>'path')) then raise exception 'Images unavailable'; end if;
 insert into public.customers(id,full_name,email,phone,address) values(item.new_customer_id,item.candidate->>'full_name',nullif(item.candidate->>'email',''),nullif(item.candidate->>'phone',''),item.candidate->>'address');
 for asset in select value from jsonb_array_elements(item.assets) loop
   insert into public.customer_licence_images(id,customer_id,side,path,ready) values((asset->>'id')::uuid,item.new_customer_id,asset->>'side',asset->>'path',true);
 end loop;
 update public.customer_detail_requests set status='approved',approved_customer_id=item.new_customer_id,candidate='{}',assets='[]',recipient='' where id=target;
 insert into public.audit_logs(actor_id,action,entity,entity_id) values(auth.uid(),'request_approved','customer_detail_requests',target);
 return item.new_customer_id;
end $$;

create function public.close_customer_request(target uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target for update;
 if not found or item.status='approved' then raise exception 'Cannot close this request'; end if;
 -- Avoid late uploads racing deletion. The HTTP handler has a 60-second limit.
 if item.status='uploading' and item.upload_started_at>now()-interval '10 minutes' then raise exception 'Upload in progress. Retry removal after ten minutes'; end if;
 update public.customer_detail_requests set status='closing' where id=target;
 return item.assets;
end $$;

create function public.finish_customer_request_cleanup(target uuid) returns void
language plpgsql security definer set search_path='' as $$
declare item public.customer_detail_requests;
begin
 if not (public.has_permission('customers.read') and public.has_permission('customers.write') and public.has_permission('customers.licence_read') and public.has_permission('customers.licence_manage')) then raise exception 'Access denied' using errcode='42501'; end if;
 select * into item from public.customer_detail_requests where id=target and status='closing' for update;
 if not found then raise exception 'Close the request first'; end if;
 if exists(select 1 from jsonb_array_elements(item.assets) a(value) join storage.objects o on o.bucket_id='customer-licences' and o.name=a.value->>'path') then raise exception 'Remove request objects through Storage before cleanup'; end if;
 update public.customer_detail_requests set status='discarded',candidate='{}',assets='[]',recipient='' where id=target and status='closing';
 if not found then raise exception 'Close the request first'; end if;
 insert into public.audit_logs(actor_id,action,entity,entity_id) values(auth.uid(),'request_removed','customer_detail_requests',target);
end $$;

revoke all on function public.create_customer_request(text,text,text,text),public.replace_customer_request(uuid,text,text),public.approve_customer_request(uuid),public.close_customer_request(uuid),public.finish_customer_request_cleanup(uuid) from public,anon,authenticated;
grant execute on function public.create_customer_request(text,text,text,text),public.replace_customer_request(uuid,text,text),public.approve_customer_request(uuid),public.close_customer_request(uuid),public.finish_customer_request_cleanup(uuid) to authenticated;
revoke all on function public.verify_customer_request(text,text),public.begin_customer_request_submission(text,text,uuid,jsonb,jsonb),public.finish_customer_request_submission(uuid) from public,anon,authenticated;
grant execute on function public.verify_customer_request(text,text),public.begin_customer_request_submission(text,text,uuid,jsonb,jsonb),public.finish_customer_request_submission(uuid) to service_role;

-- Existing test reset must not leave pending identity submissions behind or race
-- a public upload. Make operators remove requests explicitly before resetting.
create function public.guard_customer_request_reset() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.customer_detail_requests where status not in ('approved','discarded')) then
   raise exception 'Close and remove all customer detail requests before resetting test data';
 end if;
 return new;
end $$;
revoke all on function public.guard_customer_request_reset() from public,anon,authenticated;
create trigger guard_reset_customer_requests before insert on public.test_reset_jobs for each row execute function public.guard_customer_request_reset();
commit;
