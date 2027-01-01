import { redirect } from 'next/navigation';
import { AuthCard } from '../../components/auth-card';
import { publicSupabaseConfig } from '../../lib/env';
import { supabaseServer } from '../../lib/supabase/server';
import { chooseTenant } from './actions';

export default async function SelectTenant() {
  if (!publicSupabaseConfig()) redirect('/setup');
  const db = await supabaseServer();
  const { data: { user } } = await db.auth.getUser();
  if (!user) redirect('/login');
  const { data: memberships } = await db.rpc('my_memberships');
  const active = (memberships ?? []).filter(item => item.active);
  if (!active.length) redirect('/access-pending');
  if (active.length === 1) redirect('/dashboard');
  return <AuthCard title="Choose a dealership" description="Your account belongs to more than one MotorNexa workspace. Select the dealership to open.">
    <div className="form-stack">
      {active.map(item => <form action={chooseTenant} key={item.tenant_id}>
        <input type="hidden" name="tenant_id" value={item.tenant_id} />
        <button className="button primary" type="submit">{item.tenant_name}</button>
      </form>)}
    </div>
  </AuthCard>;
}
