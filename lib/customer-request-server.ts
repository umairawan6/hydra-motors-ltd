import 'server-only';
import {createHash,randomBytes,randomInt} from 'node:crypto';
import {requireStaff} from './auth/session';
import {canManageRequests} from './customer-requests';
import {redirect} from 'next/navigation';

export function secretHash(value:string) {return createHash('sha256').update(value).digest('hex');}
export function requestSecrets() {
  const token=randomBytes(32).toString('hex'),code=String(randomInt(10_000_000,100_000_000));
  return {token,code,tokenHash:secretHash(token),codeHash:secretHash(`${token}:${code}`)};
}
export async function requireRequestStaff() {
  const staff=await requireStaff('customers.write');
  if(!canManageRequests(staff.permissions)) redirect('/dashboard?notice=forbidden');
  return staff;
}
