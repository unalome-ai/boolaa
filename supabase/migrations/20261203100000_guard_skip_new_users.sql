-- Sign up with Apple/Google failed once device_verification_enforced was switched on: GoTrue
-- creates the auth.users row and then updates encrypted_password in the same request, and
-- guard_sensitive_auth_change (20261122220000) rejected that write with 'reauthentication
-- required' (HTTP 500 on /token?grant_type=id_token).
--
-- The guard stops a stolen session from changing the password or email. An account that has
-- never signed in has no session to steal, so its writes pass. Every other rule is unchanged.

create or replace function public.guard_sensitive_auth_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_enforced boolean := coalesce((select device_verification_enforced from app_settings where id), false);
begin
  -- A recovery / magic-link code was just used: remember it for the new-password step.
  if coalesce(old.recovery_token, '') <> '' and coalesce(new.recovery_token, '') = ''
     and new.encrypted_password is not distinct from old.encrypted_password then
    insert into auth_recovery_grants (user_id) values (new.id)
    on conflict (user_id) do update set granted_at = now();
  end if;

  -- Operators (SQL, never GoTrue or clients): `set local boolaa.bypass_auth_guard = 'on';`
  if not v_enforced or current_setting('boolaa.bypass_auth_guard', true) = 'on' then return new; end if;

  -- Account creation (OAuth / id_token sign-up): never signed in, so no session exists yet.
  if old.last_sign_in_at is null then return new; end if;

  if new.encrypted_password is distinct from old.encrypted_password then
    if public.has_fresh_sensitive_proof(new.id) then
      null;
    elsif exists (select 1 from auth_recovery_grants where user_id = new.id and granted_at > now() - interval '10 minutes') then
      delete from auth_recovery_grants where user_id = new.id; -- one password per reset code
    else
      raise exception 'reauthentication required' using errcode = '42501';
    end if;
  end if;

  if coalesce(new.email_change, '') <> '' and new.email_change is distinct from old.email_change
     and not public.has_fresh_sensitive_proof(new.id) then
    raise exception 'reauthentication required' using errcode = '42501';
  end if;

  return new;
end;
$$;
revoke execute on function public.guard_sensitive_auth_change() from public, anon, authenticated;
