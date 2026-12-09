import {customerRequestStatus} from '../../../../lib/customer-requests';
import Link from 'next/link';
import {requireRequestStaff} from '../../../../lib/customer-request-server';
import {CustomerRequestLink} from '../../../../components/customer-request-link';

export default async function CustomerRequests() {
  const {db}=await requireRequestStaff();
  const {data,error}=await db.from('customer_detail_requests').select('id,recipient,channel,status,expires_at,created_at').order('created_at',{ascending:false}).limit(100);
  if(error) throw new Error('Unable to load customer requests. Apply the customer request migration.');
  return <><div className="page-heading"><div><h1>Customer detail requests</h1><Link className="text-link" href="/dashboard/customers">Back to customers</Link></div></div><section className="card"><h2>Request customer details</h2><p className="muted">Create a blank form for a new customer. Share the link manually and the access code separately. Review submissions before creating a customer; existing records are never overwritten.</p><CustomerRequestLink /></section><section className="card"><h2>Recent requests</h2><p className="muted small">Showing the latest 100. Remove expired or unwanted submissions promptly; automatic retention cleanup is not yet configured.</p><div className="table-scroll"><table><thead><tr><th>Recipient</th><th>Status</th><th>Expires</th><th>Review</th></tr></thead><tbody>{data?.map(item=><tr key={item.id}><td>{item.recipient || 'Removed'} · {item.channel}</td><td><span className="badge">{customerRequestStatus(item.status,item.expires_at)}</span></td><td>{new Date(item.expires_at).toLocaleString('en-GB',{timeZone:'Europe/London'})}</td><td><Link className="text-link" href={`/dashboard/customers/requests/${item.id}`}>Open request</Link></td></tr>)}</tbody></table></div>{!data?.length && <p className="empty-state">No requests yet.</p>}</section></>;
}
