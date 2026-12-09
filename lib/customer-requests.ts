import {z} from 'zod';
import {customerSchema} from './business/validation';

export const requestPermissions = ['customers.read','customers.write','customers.licence_read','customers.licence_manage'] as const;
export function canManageRequests(permissions:readonly string[]) {
  return requestPermissions.every(permission=>permissions.includes(permission));
}
export const requestContactSchema=z.object({
  channel:z.enum(['email','phone']),
  recipient:z.string().trim().min(5).max(254),
}).superRefine((value,ctx)=>{
  if(value.channel==='email' ? !z.email().safeParse(value.recipient).success : !/^\+?[\d ()-]{7,40}$/.test(value.recipient))
    ctx.addIssue({code:'custom',path:['recipient'],message:'Enter a valid email address or phone number.'});
});
export const requestCredentialsSchema=z.object({token:z.string().regex(/^[a-f0-9]{64}$/),code:z.string().regex(/^\d{8}$/)});
export const requestCustomerSchema=customerSchema.extend({address:z.string().trim().min(5,'Enter your full address.').max(1000)})
  .refine(value=>Boolean(value.phone || value.email),'Enter an email address or phone number.');
// Keep two images and multipart overhead below Vercel's request-body limit.
export const requestImageLimit=2*1024*1024;
export const requestBodyLimit=4*1024*1024+100_000;
export function customerRequestStatus(status:string,expires:string) {
  return status==='pending' && new Date(expires).getTime()<Date.now() ? 'expired' : status;
}
export type RequestAsset={id:string;side:'front'|'back';path:string};
export type CustomerRequestRow={id:string;recipient:string;channel:string;status:string;expires_at:string;created_at:string;submitted_at:string|null;approved_customer_id:string|null;candidate:{full_name?:string;email?:string;phone?:string;address?:string};assets:RequestAsset[]};
