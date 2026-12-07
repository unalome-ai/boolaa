-- In-app feedback: Settings → "Send feedback" (web, iOS, Android).
--
-- A signed-in user sends a problem report or an improvement idea. Rows are write-only for clients:
-- authenticated users can insert their own rows and read nothing back (no select policy), so
-- clients insert with `Prefer: return=minimal`. The team reads them in Supabase Studio.
--
-- Errors clients map:
--   'too many feedback'  (54000)  more than 10 rows from the same user in the last hour.
--   check violations    (23514)  empty / over-long message, unknown kind or platform.

create table public.feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid default auth.uid() references auth.users (id) on delete set null,
  bubble_id uuid references public.bubbles (id) on delete set null,
  kind text not null check (kind in ('problem', 'idea')),
  message text not null check (char_length(btrim(message)) between 1 and 4000),
  platform text not null check (platform in ('web', 'ios', 'android')),
  app_version text check (char_length(app_version) <= 40),
  locale text check (char_length(locale) <= 16),
  device text check (char_length(device) <= 120),
  created_at timestamptz not null default now()
);

create index feedback_created_at_idx on public.feedback (created_at desc);
create index feedback_user_recent_idx on public.feedback (user_id, created_at desc);

alter table public.feedback enable row level security;

create policy "feedback: insert own"
  on public.feedback for insert to authenticated
  with check (
    user_id = auth.uid()
    and (bubble_id is null or public.is_bubble_member(bubble_id))
  );

grant insert on public.feedback to authenticated;

-- Simple flood guard: at most 10 rows per user per hour.
create function public.feedback_rate_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if (select count(*) from public.feedback
      where user_id = new.user_id and created_at > now() - interval '1 hour') >= 10 then
    raise exception 'too many feedback' using errcode = '54000';
  end if;
  return new;
end;
$$;

revoke all on function public.feedback_rate_limit() from public, anon, authenticated;

create trigger feedback_rate_limit
  before insert on public.feedback
  for each row execute function public.feedback_rate_limit();
