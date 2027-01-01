'use server';
import { redirect } from 'next/navigation';
import { z } from 'zod';
import { supabaseServer } from '../../lib/supabase/server';

export async function chooseTenant(form: FormData) {
  const tenant = z.uuid().safeParse(form.get('tenant_id'));
  if (!tenant.success) redirect('/select-tenant');
  const db = await supabaseServer();
  const { error } = await db.rpc('set_active_tenant', { target: tenant.data });
  if (error) redirect('/select-tenant');
  redirect('/dashboard');
}
