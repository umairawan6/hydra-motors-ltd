import 'server-only';
import { redirect } from 'next/navigation';
import { publicSupabaseConfig } from '../env';
import { supabaseServer } from '../supabase/server';
import { can, type Permission } from './permissions';

export type StaffProfile = {
  id: string;
  full_name: string;
  email: string;
  role: string;
  active: boolean;
};

export type TenantContext = {
  id: string;
  name: string;
  slug: string;
  logo_path: string | null;
  tagline: string;
  contact_email: string;
  contact_phone: string;
};

export async function requireStaff(permission?: Permission) {
  if (!publicSupabaseConfig()) redirect('/setup');
  const db = await supabaseServer();
  const { data: { user }, error: userError } = await db.auth.getUser();
  if (userError || !user) redirect('/login');
  const { data: profile, error } = await db.from('profiles').select('id,full_name,email').eq('id', user.id).maybeSingle();
  if (error) throw new Error('Unable to verify staff access. Check database migrations and connection.');
  if (!profile) redirect('/access-pending');
  const { data: memberships, error: membershipError } = await db.rpc('my_memberships');
  if (membershipError) throw new Error('Unable to load tenant membership. Apply the multi-tenant migration.');
  const active = (memberships ?? []).filter(item => item.active);
  if (!active.length) redirect('/access-pending');
  const selected = active.find(item => item.selected) ?? (active.length === 1 ? active[0] : null);
  if (!selected) redirect('/select-tenant');
  const { data: tenant, error: tenantError } = await db.from('tenants').select('id,name,slug,logo_path,tagline,contact_email,contact_phone').eq('id', selected.tenant_id).maybeSingle();
  if (tenantError || !tenant) throw new Error('Unable to load the active dealership.');
  const { data: permissions, error: permissionError } = await db.rpc('effective_permissions');
  if (permissionError) throw new Error('Unable to load permissions. Apply the access migration.');
  const granted = permissions ?? [];
  if (permission && !can(granted, permission)) redirect('/dashboard?notice=forbidden');
  return {
    db,
    user,
    profile: { ...profile, role: selected.role, active: selected.active } satisfies StaffProfile,
    tenant: tenant as TenantContext,
    memberships: memberships ?? [],
    permissions: granted,
  };
}
