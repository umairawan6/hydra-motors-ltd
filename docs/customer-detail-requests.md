# Customer self-service requests

## Staff workflow

1. Open **Customers → Request customer details**. Manual customer entry remains available.
2. Enter the intended recipient's email or phone and create a request. No email or SMS is sent automatically.
3. Copy the private link into your chosen email/message. Give the eight-digit access code separately, for example in a phone call to the intended customer. Codes are manually delivered access checks, not automated verification of phone/email ownership.
4. The customer opens the link, enters the code, completes a blank form and optionally photographs/uploads licence front/back. No existing records or images are displayed publicly.
5. Open the request in the portal, check the details, images and existing customers for duplicates, then **Approve and create customer**. Review does not automatically verify identity or authenticity of a licence.
6. Approval creates a new customer and associates the already private files with their normal licence section. For an existing customer, update their record manually and remove the request instead; this first version never overwrites or merges existing customers.

Requires `customers.read`, `customers.write`, `customers.licence_read` and `customers.licence_manage` together. These licence permissions are administrator-only by default; staff roles without them cannot read request submissions or manage links.

## Links and files

- Requests expire after 48 hours and lock after ten wrong codes, counted atomically in PostgreSQL. A pending request can be replaced, immediately invalidating its old token/code and resetting its expiry/attempts. Already submitted requests cannot be reopened.
- Tokens use 32 random bytes. Only SHA-256 token and token-bound code digests are stored; neither original secret is recoverable. Staff see secrets once, in the creation/replacement response. The token uses a URL fragment so it is absent from the initial HTTP URL, referrers and server access logs. The browser removes it after verification, keeps credentials in memory only and sends them in same-origin POST/PUT bodies. Reopen the original link after a refresh.
- Public APIs return verification/submission status only, never customer details, file paths or download links. Anonymous/authenticated Data API users cannot execute their service-only RPCs or select raw request hashes. All tables have RLS. Staff mutations check active permissions inside the database as well as the server action.
- Licence images are optional. Public uploads accept JPG/PNG/WebP content signatures, up to 2 MB per side (two images below Vercel's request-body limit); HEIC/PDF/SVG are rejected. The public form supports rear-camera capture where the browser permits it. The usual staff upload limit remains 3 MB per side.
- Files use the existing private `customer-licences` bucket. Server-only privileged uploads are scoped to paths reserved by a verified, one-use submission. Before approval, the files have no normal customer licence metadata and are inaccessible through ordinary staff Storage policies; a separate permission-checked staff route streams review images with `private, no-store`. Approval atomically creates the customer/metadata without copying files.
- An atomic database claim prevents duplicate/concurrent submissions. Images must exist before finalization and approval. Interrupted uploads retain their reserved paths for cleanup and never create a partial customer. No object deletion is performed with SQL.

## Cleanup and retention

Staff must review and remove expired/unneeded requests promptly with **Close and remove details**. This first closes the request, deletes reserved files via the Storage API, then clears personal details and file paths. A failed deletion remains `closing` and can be retried. Uploading requests cannot be closed for ten minutes, preventing late uploads racing cleanup (HTTP handler maximum 60 seconds). Approved request details/paths are cleared; the customer record and private images then follow the normal customer-document process. Minimal request/audit state remains.

Automatic retention cleanup is not configured. Agree and publish the dealership's identity-document retention period before requesting real licences. Backups may retain deleted data under their own retention policy. The public form explains the purpose, optional uploads and contact address without promising an unimplemented deletion schedule.

The existing test reset is blocked while any pending, uploading, submitted or closing request exists. Remove those requests explicitly first. It does not silently erase pending identity submissions. No live reset is part of this feature.

## Setup and release

Apply `supabase/migrations/20261209173740_customer_detail_requests.sql` to the existing database as an incremental migration before deploying the app. Do not rerun the starter schema or reset the database. Existing server-only `SUPABASE_SECRET_KEY` (or service-role fallback), public Supabase URL/key and private `customer-licences` bucket are required; do not put the secret in a `NEXT_PUBLIC_` variable. No new provider, bucket or paid service is required.

Local `npm run check` covers RLS/column grants, role denial, expiry, code lockout, replacement, single-use claims, approval idempotency, file existence, interrupted-upload cleanup and reset safeguards, plus public API origin/size/content validation. A hosted migration, real Storage delivery and a controlled mobile/browser submission must be verified before enabling use. Never use real licence images as test fixtures. The public API also records a database-backed attempt counter per hashed IP and token. Per-request code lockout, the 100-new-requests/day staff limit and this counter are not platform DDoS protection.

Implementation evidence (9 December 2026): 192 tests passed in 18 files; lint, TypeScript and production build passed on Next.js 16.4.6; the complete dependency audit reported zero vulnerabilities. The built public code-entry screen was visually checked locally. Owner-approved hosted migration and release completed on 9 December 2026 at 46d5259. Live browser request/code/details submission/staff approval passed; the resulting synthetic customer was archived. Two public-logo test images passed live public API upload and private staff viewing; approval with both images passed in a rollback-only database check, followed by Storage API removal and request cleanup. No real identity documents were used. Browser file-chooser automation stalled; full phone camera/file-picker submission still needs acceptance. GitHub run 48364388103 and Vercel deployment 6dB5J2kyHB3CsYZt71h1MNEK4Nfp succeeded.

Automatic email/SMS delivery, automatic retention jobs, existing-customer merge and multi-tenant branding/isolation remain separate work. This is the existing single-dealership portal.
