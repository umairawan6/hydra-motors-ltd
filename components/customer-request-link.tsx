'use client';
import {useActionState,useState} from 'react';
import {createCustomerRequest,replaceCustomerRequest,type RequestLinkState} from '../app/dashboard/customers/requests/actions';
import {SubmitButton} from './submit-button';

export function CustomerRequestLink({id}:{id?:string}) {
  const [state,action]=useActionState<RequestLinkState,FormData>(id ? replaceCustomerRequest : createCustomerRequest,{});
  const [copyState,setCopyState]=useState('');
  return <div><form action={action} className="form-stack">{id ? <><input name="id" value={id} type="hidden" /><label className="check-label"><input type="checkbox" name="confirm" required />Revoke the old link and access code</label></> : <><label>Share using<select name="channel"><option value="phone">Phone / WhatsApp</option><option value="email">Email</option></select></label><label>Recipient email or phone<input name="recipient" required maxLength={254} autoComplete="off" /></label></>}
    {state.error && <p className="alert danger" role="alert">{state.error}</p>}<SubmitButton>{id ? 'Replace link' : 'Create request link'}</SubmitButton></form>
    {state.token && <section className="card form-stack" aria-label="Share customer request"><p role="status">{state.success}</p><label>Private link<input readOnly value={`${typeof window==='undefined' ? '' : window.location.origin}/customer-details#${state.token}`} onFocus={event=>event.target.select()} /></label><button className="button secondary" onClick={async()=>{try{await navigator.clipboard.writeText(`${window.location.origin}/customer-details#${state.token}`);setCopyState('Link copied.');}catch{setCopyState('Select and copy the link above.');}}}>Copy link</button><p role="status">{copyState}</p><p>Access code: <strong>{state.code}</strong></p><p className="muted small">Share this code separately with the intended customer, for example by a phone call. Link and code expire after 48 hours. No message has been sent automatically.</p></section>}
  </div>;
}
