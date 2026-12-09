'use server';
import {revalidatePath} from 'next/cache';
import {redirect} from 'next/navigation';
import {z} from 'zod';
import {requireRequestStaff,requestSecrets} from '../../../../lib/customer-request-server';
import {requestContactSchema,type RequestAsset} from '../../../../lib/customer-requests';
import {supabaseAdmin} from '../../../../lib/supabase/admin';
import type {ActionState} from '../../../../lib/validation';

export type RequestLinkState=ActionState & {token?:string;code?:string};
export async function createCustomerRequest(_state:RequestLinkState,form:FormData):Promise<RequestLinkState> {
  const {db}=await requireRequestStaff();
  const input=requestContactSchema.safeParse({channel:form.get('channel'),recipient:form.get('recipient')});
  if(!input.success) return {error:input.error.issues[0].message};
  const secrets=requestSecrets();
  const {error}=await db.rpc('create_customer_request',{recipient_value:input.data.recipient,channel_value:input.data.channel,token_digest:secrets.tokenHash,code_digest:secrets.codeHash});
  if(error) return {error:'Unable to create request. Check the migration, access and daily request limit.'};
  revalidatePath('/dashboard/customers/requests');
  return {success:'Request created. Copy the link now and share the access code separately. Neither can be recovered later.',token:secrets.token,code:secrets.code};
}
export async function replaceCustomerRequest(_state:RequestLinkState,form:FormData):Promise<RequestLinkState> {
  const {db}=await requireRequestStaff();const id=z.uuid().safeParse(form.get('id'));
  if(!id.success || form.get('confirm')!=='on') return {error:'Confirm replacement of the old link.'};
  const secrets=requestSecrets();
  const {error}=await db.rpc('replace_customer_request',{target:id.data,token_digest:secrets.tokenHash,code_digest:secrets.codeHash});
  if(error) return {error:'Only pending requests can be replaced. Refresh and check its status.'};
  revalidatePath('/dashboard/customers/requests');
  return {success:'Old link revoked. Share this new link and code separately.',token:secrets.token,code:secrets.code};
}
export async function approveCustomerRequest(_state:ActionState,form:FormData):Promise<ActionState> {
  const {db}=await requireRequestStaff();const id=z.uuid().safeParse(form.get('id'));
  if(!id.success || form.get('confirm')!=='on') return {error:'Confirm that you checked the details, images and existing customers for duplicates.'};
  const {data,error}=await db.rpc('approve_customer_request',{target:id.data});
  if(error) return {error:'Unable to approve this submission. Refresh and check its status.'};
  revalidatePath('/dashboard/customers');revalidatePath('/dashboard/customers/requests');revalidatePath('/dashboard');
  redirect(`/dashboard/customers/${data}?saved=1`);
}
export async function discardCustomerRequest(_state:ActionState,form:FormData):Promise<ActionState> {
  const {db}=await requireRequestStaff();const id=z.uuid().safeParse(form.get('id'));
  if(!id.success || form.get('confirm')!=='on') return {error:'Confirm permanent removal of the submitted details and images.'};
  // Lock out submission/approval before touching objects. Failed cleanup stays retryable.
  const {data,error}=await db.rpc('close_customer_request',{target:id.data});
  if(error) return {error:'Unable to close this request. Approved customers must be managed from their customer record.'};
  const assets=data as unknown as RequestAsset[];
  if(assets.length) {
    const removed=await supabaseAdmin().storage.from('customer-licences').remove(assets.map(asset=>asset.path));
    if(removed.error) return {error:'Request closed. Image cleanup failed; retry removal.'};
  }
  const result=await db.rpc('finish_customer_request_cleanup',{target:id.data});
  revalidatePath('/dashboard/customers/requests');
  return result.error ? {error:'Request closed; retry cleanup to finish removing its details.'} : {success:'Request closed and submitted details/images removed.'};
}
