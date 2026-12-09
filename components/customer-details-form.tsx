'use client';
import {useState,type FormEvent} from 'react';
import {requestImageLimit} from '../lib/customer-requests';

export function CustomerDetailsForm() {
  const [verified,setVerified]=useState(false),[complete,setComplete]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState('');
  const [credentials,setCredentials]=useState({token:'',code:''});
  async function verify(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();setError('');setBusy(true);
    const form=new FormData(event.currentTarget);const token=window.location.hash.slice(1),code=String(form.get('code') ?? '');
    try {
      const response=await fetch('/customer-details/api',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({token,code}),cache:'no-store'});
      if(!response.ok) throw new Error('This link or code is unavailable, expired or locked. Check the code or ask the dealership for a new request.');
      setCredentials({token,code});setVerified(true);window.history.replaceState(null,'',window.location.pathname);
    } catch(problem) {setError(problem instanceof Error ? problem.message : 'Unable to open the form. Please retry.');} finally {setBusy(false);}
  }
  async function submit(event:FormEvent<HTMLFormElement>) {
    event.preventDefault();setError('');const form=new FormData(event.currentTarget);
    for(const side of ['front','back']) {const file=form.get(side);if(file instanceof File && file.size>requestImageLimit){setError('Use images up to 2 MB per side. Reduce the image size or ask the dealership for help.');return;}}
    form.set('token',credentials.token);form.set('code',credentials.code);setBusy(true);
    try {
      const response=await fetch('/customer-details/api',{method:'PUT',body:form,cache:'no-store'});
      const result=await response.json();if(!response.ok) throw new Error(result.error || 'Submission failed. Please retry or contact the dealership.');
      setComplete(true);setCredentials({token:'',code:''});
    } catch(problem){setError(problem instanceof Error ? problem.message : 'Unable to submit. Please retry.');} finally {setBusy(false);}
  }
  if(complete) return <div role="status"><h2>Details submitted</h2><p>Thank you. The dealership will review your details. This request is now closed. Contact Hydra Motors if you need a correction.</p></div>;
  return <>{error && <p className="alert danger" role="alert">{error}</p>}{!verified ? <form className="form-stack" onSubmit={verify}><p>Enter the eight-digit access code shared separately by the dealership. Do not share your link or code.</p><label>Access code<input name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]{8}" maxLength={8} required /></label><button className="button primary" disabled={busy}>{busy ? 'Checking…' : 'Open secure form'}</button></form> : <form className="form-stack" onSubmit={submit}><label>Full name<input name="full_name" autoComplete="name" maxLength={120} required /></label><label>Email<input name="email" type="email" autoComplete="email" maxLength={254} /></label><label>Phone<input name="phone" type="tel" autoComplete="tel" maxLength={40} /></label><p className="muted small">Provide at least an email address or phone number.</p><label>Full address including postcode<textarea name="address" autoComplete="street-address" maxLength={1000} minLength={5} required rows={4} /></label><fieldset className="form-stack"><legend>Driving licence (optional)</legend><p className="muted small">Only provide a licence if the dealership requested it for identity or handover checks. Images are private to authorized staff and are not printed on invoices. JPG, PNG or WebP, up to 2 MB per side. On a phone, you can choose a photo or use the camera. HEIC is not supported.</p>{(['front','back'] as const).map(side=><label key={side}>{side==='front' ? 'Front image' : 'Back image'}<input type="file" name={side} accept="image/jpeg,image/png,image/webp" capture="environment" /></label>)}</fieldset><p className="muted small">Hydra Motors Ltd uses these details to prepare your customer record and sale documents. Only authorized staff can review licence images. Contact hydramotorsltd@gmail.com to ask about your information or removal of an unneeded licence. Ask the dealership about its document retention period before uploading.</p><label className="check-label"><input type="checkbox" name="confirm" required />I confirm these are my details and understand how they will be used.</label><button className="button primary" disabled={busy}>{busy ? 'Submitting…' : 'Submit details for review'}</button></form>}</>;
}
