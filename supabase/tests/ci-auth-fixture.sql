-- CI only: minimal Auth contract on a disposable PostgreSQL instance.
-- Never run this fixture in Supabase; Auth already supplies these objects.
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create table auth.users(
 id uuid primary key,
 email text,
 email_confirmed_at timestamptz,
 last_sign_in_at timestamptz,
 deleted_at timestamptz,
 raw_app_meta_data jsonb default '{}'::jsonb
);
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid;
$$;
grant usage on schema auth to anon,authenticated;
grant execute on function auth.uid() to anon,authenticated;
