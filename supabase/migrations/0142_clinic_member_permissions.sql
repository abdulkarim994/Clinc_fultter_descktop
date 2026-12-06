-- Owner-controlled, deny-by-default read permissions for clinic accounts.
begin;

alter table app_private.tenant_members
  add column if not exists permissions jsonb not null default
    '{"patients_records":false,"xrays":false,"finance":false,"inventory":false}'::jsonb;

update app_private.tenant_members
   set permissions = '{"patients_records":false,"xrays":false,"finance":false,"inventory":false}'::jsonb
 where permissions is null;

alter table app_private.tenant_members
  alter column permissions set default
    '{"patients_records":false,"xrays":false,"finance":false,"inventory":false}'::jsonb,
  alter column permissions set not null;

alter table app_private.tenant_members
  drop constraint if exists tenant_members_permissions_shape;
alter table app_private.tenant_members
  add constraint tenant_members_permissions_shape check (
    jsonb_typeof(permissions) = 'object'
    and permissions - array['patients_records','xrays','finance','inventory'] = '{}'::jsonb
    and jsonb_typeof(coalesce(permissions->'patients_records', 'false'::jsonb)) = 'boolean'
    and jsonb_typeof(coalesce(permissions->'xrays', 'false'::jsonb)) = 'boolean'
    and jsonb_typeof(coalesce(permissions->'finance', 'false'::jsonb)) = 'boolean'
    and jsonb_typeof(coalesce(permissions->'inventory', 'false'::jsonb)) = 'boolean'
  );

revoke all on app_private.tenant_members from public, anon, authenticated;
commit;
