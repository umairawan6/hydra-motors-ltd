import { chooseTenant } from '../app/select-tenant/actions';

export function TenantSwitcher({ memberships, current }: { memberships: { tenant_id: string; tenant_name: string; active: boolean; selected: boolean }[]; current: string }) {
  const active = memberships.filter(item => item.active);
  if (active.length < 2) return null;
  return <form action={chooseTenant} className="tenant-switcher">
    <label className="muted small">Dealership
      <select name="tenant_id" defaultValue={current}>
        {active.map(item => <option key={item.tenant_id} value={item.tenant_id}>{item.tenant_name}</option>)}
      </select>
    </label>
    <button className="button secondary" type="submit">Switch</button>
  </form>;
}
