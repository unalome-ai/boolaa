-- Polls in chat (docs/boolaa-spec.md, "Polls").
--
--  1. A poll is a chat message (`chat_messages.kind = 'poll'`, `content` = the question), so it gets the
--     chat's pages, live updates, unread counts, push, search, reports, reactions and deletion for free.
--     Clients that don't know polls show the question as a plain text message.
--  2. public.polls (one per poll message): question, `multiple` (creator's choice), closed_at.
--     public.poll_options: 2-10 options, text 1-80 characters, in `position` order.
--     public.poll_votes: one row per (user, option). Names are visible to the bubble (not anonymous).
--  3. Writes only through RPCs: create_poll, vote_poll (replaces the caller's choice), close_poll
--     (creator only; a closed poll keeps its results and takes no votes).
--  4. Reads: members of the bubble with a verified session; polls/options hidden when the creator is in a
--     block relationship with the reader (like the message), votes hidden when the voter is.
--  5. Soft-deleting the message deletes the poll (options and votes cascade).
--  6. Realtime: polls (UPDATE for closing) and poll_votes (INSERT / DELETE). Vote DELETE events carry only
--     the random id. Options never change after creation.
--  7. export_my_data adds the polls the user created and the votes they cast.
--
-- Errors clients map: 'invalid poll' (question / option count or length, duplicate options),
-- 'poll not found' (unknown, other bubble, blocked creator, deleted message), 'poll closed',
-- 'invalid poll vote' (several options on a single-choice poll, option of another poll),
-- 'only the poll creator can close it'.

-- 1 -------------------------------------------------------------------------
alter table public.chat_messages
  add column kind text not null default 'text' check (kind in ('text', 'poll'));

-- 2 -------------------------------------------------------------------------
create table public.polls (
  id          uuid primary key default gen_random_uuid(),
  message_id  uuid not null unique references public.chat_messages (id) on delete cascade,
  bubble_id   uuid not null references public.bubbles (id) on delete cascade,
  creator_id  uuid not null references public.users (id) on delete cascade,
  question    text not null check (char_length(question) between 1 and 200),
  multiple    boolean not null default false,
  closed_at   timestamptz,
  created_at  timestamptz not null default now()
);
create index polls_bubble_idx on public.polls (bubble_id);
create index polls_creator_idx on public.polls (creator_id);

create table public.poll_options (
  id        uuid primary key default gen_random_uuid(),
  poll_id   uuid not null references public.polls (id) on delete cascade,
  position  smallint not null check (position between 0 and 9),
  text      text not null check (char_length(text) between 1 and 80),
  unique (poll_id, position)
);

create table public.poll_votes (
  id          uuid primary key default gen_random_uuid(),
  poll_id     uuid not null references public.polls (id) on delete cascade,
  option_id   uuid not null references public.poll_options (id) on delete cascade,
  bubble_id   uuid not null references public.bubbles (id) on delete cascade,
  user_id     uuid not null references public.users (id) on delete cascade,
  created_at  timestamptz not null default now(),
  unique (option_id, user_id)
);
create index poll_votes_poll_idx on public.poll_votes (poll_id);
create index poll_votes_user_idx on public.poll_votes (user_id);
create index poll_votes_bubble_idx on public.poll_votes (bubble_id);

alter table public.polls        enable row level security;
alter table public.poll_options enable row level security;
alter table public.poll_votes   enable row level security;
revoke all on public.polls, public.poll_options, public.poll_votes from anon, authenticated;
grant select on public.polls, public.poll_options, public.poll_votes to authenticated;

-- 4 -------------------------------------------------------------------------
create policy polls_select on public.polls for select to authenticated
  using (public.is_bubble_member(bubble_id) and not public.is_blocked_with(creator_id));
create policy poll_options_select on public.poll_options for select to authenticated
  using (exists (select 1 from public.polls p where p.id = poll_id
                  and public.is_bubble_member(p.bubble_id) and not public.is_blocked_with(p.creator_id)));
create policy poll_votes_select on public.poll_votes for select to authenticated
  using (public.is_bubble_member(bubble_id) and not public.is_blocked_with(user_id));
do $$
declare t text;
begin
  foreach t in array array['polls', 'poll_options', 'poll_votes']
  loop
    execute format(
      'create policy require_verified_session on public.%I as restrictive for all to authenticated
         using ((select public.is_session_verified())) with check ((select public.is_session_verified()))', t);
  end loop;
end $$;

-- 3 -------------------------------------------------------------------------
-- Posts a poll to the bubble's chat. Options are trimmed; 2-10 distinct (case-insensitive) non-empty ones.
-- Returns {message_id, poll_id}: the message arrives through the chat's live channel like any other.
create function public.create_poll(p_bubble_id uuid, p_question text, p_options text[], p_multiple boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_question text := btrim(coalesce(p_question, ''));
  v_options  text[];
  v_message  uuid;
  v_poll     uuid;
begin
  perform public.require_verified_session();
  if p_bubble_id is null or not public.is_bubble_member(p_bubble_id) then
    raise exception 'poll not found';
  end if;
  select coalesce(array_agg(o order by i), '{}') into v_options
    from (select btrim(x) as o, i from unnest(coalesce(p_options, '{}')) with ordinality as u(x, i)) s
   where o <> '';
  if char_length(v_question) not between 1 and 200
     or cardinality(v_options) not between 2 and 10
     or exists (select 1 from unnest(v_options) o where char_length(o) > 80)
     or (select count(distinct lower(o)) from unnest(v_options) o) <> cardinality(v_options) then
    raise exception 'invalid poll';
  end if;

  insert into chat_messages (bubble_id, sender_id, content, kind)
  values (p_bubble_id, auth.uid(), v_question, 'poll')
  returning id into v_message;
  insert into polls (message_id, bubble_id, creator_id, question, multiple)
  values (v_message, p_bubble_id, auth.uid(), v_question, coalesce(p_multiple, false))
  returning id into v_poll;
  insert into poll_options (poll_id, position, text)
  select v_poll, (i - 1)::smallint, o from unnest(v_options) with ordinality as u(o, i);

  return jsonb_build_object('message_id', v_message, 'poll_id', v_poll);
end;
$$;

-- Sets the caller's choice: p_option_ids replaces whatever they picked before ('{}' takes the vote back).
-- Single-choice polls take at most one option. Returns the caller's votes: [{id, option_id}].
create function public.vote_poll(p_poll_id uuid, p_option_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_poll polls%rowtype;
  v_ids  uuid[] := coalesce((select array_agg(distinct x) from unnest(p_option_ids) x where x is not null), '{}');
begin
  perform public.require_verified_session();
  select * into v_poll from polls where id = p_poll_id;
  if v_poll.id is null or not public.is_bubble_member(v_poll.bubble_id) or public.is_blocked_with(v_poll.creator_id) then
    raise exception 'poll not found';
  end if;
  if v_poll.closed_at is not null then
    raise exception 'poll closed';
  end if;
  if (not v_poll.multiple and cardinality(v_ids) > 1)
     or exists (select 1 from unnest(v_ids) x
                 where not exists (select 1 from poll_options o where o.id = x and o.poll_id = p_poll_id)) then
    raise exception 'invalid poll vote';
  end if;

  delete from poll_votes where poll_id = p_poll_id and user_id = auth.uid() and not (option_id = any (v_ids));
  insert into poll_votes (poll_id, option_id, bubble_id, user_id)
  select p_poll_id, x, v_poll.bubble_id, auth.uid() from unnest(v_ids) x
  on conflict (option_id, user_id) do nothing;

  return coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'option_id', v.option_id))
                     from poll_votes v where v.poll_id = p_poll_id and v.user_id = auth.uid()), '[]'::jsonb);
end;
$$;

-- Closes the poll for good (creator only). Returns closed_at. Closing twice keeps the first time.
create function public.close_poll(p_poll_id uuid)
returns timestamptz
language plpgsql
security definer
set search_path = public
as $$
declare
  v_poll polls%rowtype;
begin
  perform public.require_verified_session();
  select * into v_poll from polls where id = p_poll_id;
  if v_poll.id is null or not public.is_bubble_member(v_poll.bubble_id) or public.is_blocked_with(v_poll.creator_id) then
    raise exception 'poll not found';
  end if;
  if v_poll.creator_id <> auth.uid() then
    raise exception 'only the poll creator can close it';
  end if;
  update polls set closed_at = coalesce(closed_at, now()) where id = p_poll_id returning closed_at into v_poll.closed_at;
  return v_poll.closed_at;
end;
$$;

revoke execute on function public.create_poll(uuid, text, text[], boolean) from public, anon;
revoke execute on function public.vote_poll(uuid, uuid[]) from public, anon;
revoke execute on function public.close_poll(uuid) from public, anon;
grant execute on function public.create_poll(uuid, text, text[], boolean) to authenticated;
grant execute on function public.vote_poll(uuid, uuid[]) to authenticated;
grant execute on function public.close_poll(uuid) to authenticated;

-- Clients can't turn a plain message into a poll (or fake the kind): only create_poll writes 'poll'.
create function public.chat_messages_kind_guard()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.kind = 'poll' and current_user = 'authenticated' then
    raise exception 'invalid poll';
  end if;
  return new;
end;
$$;
revoke execute on function public.chat_messages_kind_guard() from public, anon, authenticated;
create trigger chat_messages_kind_guard before insert on public.chat_messages
  for each row execute function public.chat_messages_kind_guard();

-- 5 -------------------------------------------------------------------------
create function public.chat_message_poll_deleted()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.polls where message_id = new.id;
  return null;
end;
$$;
revoke execute on function public.chat_message_poll_deleted() from public, anon, authenticated;
create trigger chat_message_poll_deleted
  after update of deleted_at on public.chat_messages
  for each row when (old.deleted_at is null and new.deleted_at is not null and new.kind = 'poll')
  execute function public.chat_message_poll_deleted();

-- 6 -------------------------------------------------------------------------
alter publication supabase_realtime add table public.polls, public.poll_votes;

-- 7 -------------------------------------------------------------------------
-- The previous export (20261124200000_chat_mentions.sql) stays as is, renamed and internal; this one adds polls.
alter function public.export_my_data() rename to export_my_data_before_polls;
revoke execute on function public.export_my_data_before_polls() from public, anon, authenticated;

create function public.export_my_data()
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  return public.export_my_data_before_polls() || jsonb_build_object(
    'polls', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'bubble_id', p.bubble_id, 'message_id', p.message_id, 'question', p.question,
               'multiple', p.multiple, 'closed_at', p.closed_at, 'created_at', p.created_at,
               'options', (select jsonb_agg(o.text order by o.position) from public.poll_options o where o.poll_id = p.id))
             order by p.created_at)
        from public.polls p where p.creator_id = v_uid), '[]'::jsonb),
    'poll_votes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'bubble_id', v.bubble_id, 'poll_id', v.poll_id, 'option', o.text, 'created_at', v.created_at)
             order by v.created_at)
        from public.poll_votes v join public.poll_options o on o.id = v.option_id
       where v.user_id = v_uid), '[]'::jsonb)
  );
end;
$$;
revoke execute on function public.export_my_data() from public, anon;
grant execute on function public.export_my_data() to authenticated;
