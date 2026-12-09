import {customerRequestStatus} from '../../../../../lib/customer-requests';
import Link from 'next/link';
import {notFound} from 'next/navigation';
import {z} from 'zod';
import {requireRequestStaff} from '../../../../../lib/customer-request-server';
import type {CustomerRequestRow} from '../../../../../lib/customer-requests';
import {CustomerRequestLink} from '../../../../../components/customer-request-link';
import {BusinessForm} from '../../../../../components/business-form';
import {approveCustomerRequest,discardCustomerRequest} from '../actions';

export default async function CustomerRequestReview({params}:{params:Promise<{id:string}>}) {
  const {db}=await requireRequestStaff();const {id}=await params;if(!z.uuid().safeParse(id).success) notFound();
  const {data,error}=await db.from('customer_detail_requests').select('id,recipient,channel,status,expires_at,created_at,submitted_at,approved_customer_id,candidate,assets').eq('id',id).maybeSingle();
  if(error) throw new Error('Unable to load request.');if(!data) notFound();
  const item=data as unknown as CustomerRequestRow;
  return <><div className="page-heading"><div><h1>Review customer request</h1><Link className="text-link" href="/dashboard/customers/requests">Back to requests</Link></div><span className="badge">{customerRequestStatus(item.status,item.expires_at)}</span></div><section className="card"><p>Recipient: {item.recipient || 'Removed'} ({item.channel})</p><p className="muted">Expires: {new Date(item.expires_at).toLocaleString('en-GB',{timeZone:'Europe/London'})}</p>{item.status==='pending' && <CustomerRequestLink id={id} />}{item.status==='uploading' && <p className="alert">Upload is in progress or was interrupted. If it remains stuck, close and remove this request, then create a replacement.</p>}{item.status==='submitted' && <><dl>{(['full_name','email','phone','address'] as const).map(field=><div key={field}><dt>{field.replace('_',' ')}</dt><dd className="multiline">{item.candidate[field] || '—'}</dd></div>)}</dl><h2>Driving licence (optional)</h2>{item.assets.length ? <ul>{item.assets.map(asset=><li key={asset.id}><a className="text-link" href={`/dashboard/customers/requests/${id}/image?side=${asset.side}`} target="_blank" rel="noreferrer">View {asset.side} image</a></li>)}</ul> : <p>No images submitted.</p>}<p className="muted">Check existing customers for duplicates before approval. This creates a new customer. If the customer already exists, update their record manually and remove this request.</p><BusinessForm action={approveCustomerRequest} submit="Approve and create customer" fields={[{name:'id',label:'Request',type:'hidden',value:id},{name:'confirm',type:'checkbox',label:'I reviewed the details and images and checked for duplicate customers',required:true}]} /></>}{item.status==='approved' && item.approved_customer_id && <Link className="text-link" href={`/dashboard/customers/${item.approved_customer_id}`}>Open approved customer</Link>}</section>{!['approved','discarded'].includes(item.status) && <section className="card"><h2>Close and remove request</h2><BusinessForm action={discardCustomerRequest} submit="Close and remove details" fields={[{name:'id',label:'Request',type:'hidden',value:id},{name:'confirm',type:'checkbox',label:'Permanently remove this request’s details and licence uploads',required:true}]} /></section>}</>;
}
