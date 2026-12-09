import {z} from 'zod';
import {requireRequestStaff} from '../../../../../../lib/customer-request-server';
import {supabaseAdmin} from '../../../../../../lib/supabase/admin';
import type {RequestAsset} from '../../../../../../lib/customer-requests';

export async function GET(request:Request,{params}:{params:Promise<{id:string}>}) {
  const {db}=await requireRequestStaff();const {id}=await params;const side=new URL(request.url).searchParams.get('side');
  if(!z.uuid().safeParse(id).success || !['front','back'].includes(side ?? '')) return new Response('Not found',{status:404});
  const {data,error}=await db.from('customer_detail_requests').select('assets').eq('id',id).eq('status','submitted').maybeSingle();
  const asset=(data?.assets as unknown as RequestAsset[]|undefined)?.find(item=>item.side===side);
  if(error || !asset) return new Response('Not found',{status:404});
  const result=await supabaseAdmin().storage.from('customer-licences').download(asset.path);
  if(result.error || !result.data) return new Response('Image unavailable',{status:404});
  return new Response(new Uint8Array(await result.data.arrayBuffer()),{headers:{'Content-Type':result.data.type,'Cache-Control':'private, no-store','Vary':'Cookie','X-Content-Type-Options':'nosniff','Content-Disposition':`inline; filename="licence-${side}"`}});
}
