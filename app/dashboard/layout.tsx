import { requireStaff } from '../../lib/auth/session';
import { can } from '../../lib/auth/permissions';
import { Navigation } from '../../components/navigation';
import { TenantSwitcher } from '../../components/tenant-switcher';
import { logout } from '../login/actions';
export const dynamic = 'force-dynamic';
export default async function DashboardLayout({ children }: { children: React.ReactNode }) {
  const { profile, permissions, tenant, memberships } = await requireStaff();
  const links = [{ href: '/dashboard', label: 'Overview' }];
  if (can(permissions, 'customers.read')) links.push({href:'/dashboard/customers',label:'Customers'});
  if (can(permissions, 'stock.read')) links.push({href:'/dashboard/vehicles',label:'Vehicle stock'});
  if (can(permissions,'sales.read_all') || can(permissions,'sales.write')) links.push({href:'/dashboard/sales',label:'Sales & invoices'});
  if (profile.role==='admin' || profile.role==='owner') links.push({href:'/dashboard/settings',label:'Invoice settings'});
  if (can(permissions,'reports.sales')) links.push({href:'/dashboard/reports',label:'Sales & profits'});
  if (can(permissions,'finance.manage')) {links.push({href:'/dashboard/finance',label:'Finance invoices'});links.push({href:'/dashboard/expenses',label:'Supplier invoices'});}
  if (can(permissions, 'users.manage')) links.push({ href: '/dashboard/users', label: 'Staff accounts' });
  if (can(permissions, 'roles.manage')) links.push({ href: '/dashboard/roles', label: 'Roles & permissions' });
  if (can(permissions, 'audit.read')) links.push({ href: '/dashboard/audit', label: 'Activity log' });
  const initials = tenant.name.slice(0, 1).toUpperCase();
  return <div className="workspace"><a href="#main-content" className="skip-link">Skip to content</a><aside className="sidebar"><div className="brand"><span className="brand-mark">{initials}</span><span>{tenant.name.toUpperCase()}<small>MOTORNEXA</small></span></div><Navigation links={links} /><p className="sidebar-footer">Dealership workspace<br />{tenant.tagline || 'MotorNexa'}</p></aside><div className="workspace-main"><header className="workspace-header"><span className="muted small">{tenant.name.toUpperCase()} / STAFF PORTAL</span><div className="header-user"><TenantSwitcher memberships={memberships} current={tenant.id} /><div><p>{profile.full_name || profile.email}</p><span className="badge">{profile.role.replaceAll('_', ' ')}</span></div><form action={logout}><button className="button secondary">Sign out</button></form></div></header><main id="main-content" className="content">{children}</main></div></div>;
}
