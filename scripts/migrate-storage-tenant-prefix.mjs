#!/usr/bin/env node
// One-off Storage move after 20270102120100_multitenant_columns.sql.
// SQL can rename storage.objects metadata, but live blobs must be copied through
// the Storage API. Requires SUPABASE_URL and a server-only service role key.
import { createClient } from '@supabase/supabase-js';

const url = process.env.NEXT_PUBLIC_SUPABASE_URL || process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SECRET_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY;
const tenant = process.env.STORAGE_TENANT_ID || '11111111-1111-4111-8111-111111111111';
if (!url || !key) {
  console.error('Set NEXT_PUBLIC_SUPABASE_URL and SUPABASE_SECRET_KEY.');
  process.exit(1);
}
const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
const buckets = ['vehicle-photos', 'invoice-pdfs', 'supplier-documents', 'customer-licences'];

async function listAll(bucket, prefix = '') {
  const items = [];
  let offset = 0;
  for (;;) {
    const { data, error } = await db.storage.from(bucket).list(prefix, { limit: 100, offset });
    if (error) throw error;
    if (!data?.length) break;
    for (const item of data) {
      const path = prefix ? `${prefix}/${item.name}` : item.name;
      if (item.id) items.push(path);
      else items.push(...await listAll(bucket, path));
    }
    if (data.length < 100) break;
    offset += 100;
  }
  return items;
}

for (const bucket of buckets) {
  const paths = await listAll(bucket);
  for (const path of paths) {
    if (path.startsWith(`${tenant}/`)) continue;
    const destination = `${tenant}/${path}`;
    const downloaded = await db.storage.from(bucket).download(path);
    if (downloaded.error || !downloaded.data) throw downloaded.error || new Error(`Missing ${bucket}/${path}`);
    const uploaded = await db.storage.from(bucket).upload(destination, downloaded.data, { upsert: false });
    if (uploaded.error) throw uploaded.error;
    const removed = await db.storage.from(bucket).remove([path]);
    if (removed.error) throw removed.error;
    console.log(`${bucket}: ${path} -> ${destination}`);
  }
}
console.log('Storage tenant prefix migration finished.');
