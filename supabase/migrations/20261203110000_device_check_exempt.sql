-- Accounts that skip the emailed device code (App Store review's demo account: reviewers sign in
-- with a password and can't read its mailbox). Rows are added by operators in SQL, per environment;
-- clients can't read or write this table. Age confirmation and suspension checks still apply.

create table public.device_check_exempt_users (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  reason     text not null,
  created_at timestamptz not null default now()
);
alter table public.device_check_exempt_users enable row level security; -- no client policies
revoke all on public.device_check_exempt_users from anon, authenticated;

create or replace function public.is_device_verified()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() is not null and (
         not coalesce((select device_verification_enforced from public.app_settings where id), false)
      or exists (select 1 from public.verified_sessions
                  where session_id = public.current_session_id() and user_id = auth.uid())
      or public.is_amr_proven_session()
      or exists (select 1 from public.device_check_exempt_users where user_id = auth.uid())
  );
$$;
