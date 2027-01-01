# MotorNexa Phase 1 — tenant isolation

This note records the apply order and the decisions that are easy to miss during rollout. It does not authorize a production merge.

## Decisions

- Shared database, one schema, `tenant_id` plus RLS. Membership lives in `tenant_memberships`, never in user-editable `user_metadata`.
- No custom access-token hook. Users can belong to several tenants and switch the active one; JWT claims would go stale until refresh, and enabling a hook would require Auth configuration on the live project.
- Global role templates (`owner`, `admin`, `manager`, `salesperson`, `accountant`) plus per-tenant custom roles. System template permission edits are platform-admin only, so one dealership cannot change another dealership's default grants.
- Platform operators live in `platform_admins` and are not a tenant role.
- Test reset stays available only behind the existing non-production env gates, and now deletes one tenant's business rows.

## Apply order

Existing files are test data that the owner no longer needs, so no existing files need moving. The SQL migration prefixes paths in the public metadata tables and does not change `storage.objects`.

1. Apply the four `20270102120*` migrations to the target database.
2. Deploy the application that reads memberships, tenant-prefixed paths, and per-tenant billing settings.
3. Confirm the existing admin can sign in. That user is backfilled as Hydra Motors `owner`.
4. Keep this change off `features/new-version` until the owner explicitly asks to merge. Merging that branch auto-deploys production.

Do not apply these migrations to a live project from this change set. The current live database is described as holding only test data (7 customers, 12 vehicles, 3 sales).
