#!/usr/bin/env bash
# Apply every repository migration to a fresh Postgres database and fail if any
# public table is missing RLS. Uses stub Auth/Storage objects so this can run
# without a full Supabase stack.
set -euo pipefail

: "${DATABASE_URL:?Set DATABASE_URL to a disposable Postgres database}"

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create table auth.users(id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;
create schema storage;
create table storage.buckets(
  id text primary key,
  name text,
  public boolean,
  file_size_limit bigint,
  allowed_mime_types text[]
);
create table storage.objects(
  id uuid primary key default gen_random_uuid(),
  bucket_id text references storage.buckets(id),
  name text
);
alter table storage.objects enable row level security;
grant usage on schema auth, storage, public to authenticated, anon, service_role;
grant execute on function auth.uid() to authenticated, anon, service_role;
grant select, insert, update, delete on storage.objects to authenticated;
SQL

for file in supabase/migrations/*.sql; do
  echo "Applying $file"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$file"
done

missing="$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -Atc "
  select coalesce(string_agg(c.relname, ', ' order by c.relname), '')
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity
")"

if [[ -n "$missing" ]]; then
  echo "Public tables without RLS: $missing" >&2
  exit 1
fi

echo "All public tables have RLS enabled."
