/**
 * Polls in chat (docs/boolaa-spec.md, "Polls"; migration 20261210100000_chat_polls.sql).
 *
 * A poll is a chat message with `kind = 'poll'`. Its poll, options and votes are loaded per chat page
 * for the poll messages held, kept in memory and merged by id. Live changes ride on the chat's own
 * channel (see `bind`): polls UPDATE (closing) and poll_votes INSERT filtered by bubble, poll_votes
 * DELETE by the random row id only. Voting is optimistic; the RPC's answer replaces your rows.
 */
import { useCallback, useEffect, useRef, useState } from "react";
import type { RealtimeChannel } from "@supabase/supabase-js";
import type { BoolaaClient } from "@/lib/supabase/client";

export const POLL_CHUNK = 100;
export const POLL_QUESTION_MAX = 200;
export const POLL_OPTION_MAX = 80;
export const POLL_OPTIONS_MIN = 2;
export const POLL_OPTIONS_MAX = 10;
/** Shown before a poll's question wherever a chat message is previewed (Home card, search). */
export const POLL_PREFIX = "📊 ";

export type PollOption = { id: string; position: number; text: string };
export type Poll = {
  id: string;
  message_id: string;
  creator_id: string;
  question: string;
  multiple: boolean;
  closed_at: string | null;
  options: PollOption[];
};
export type PollVote = { id: string; poll_id: string; option_id: string; user_id: string };

const POLL_COLUMNS = "id, message_id, creator_id, question, multiple, closed_at, options:poll_options(id, position, text)";
const VOTE_COLUMNS = "id, poll_id, option_id, user_id";

// --- Pure helpers (unit-tested in tests/polls.spec.ts) ---------------------------------------------

/** Adds a vote unless one with that id is already held. Returns `votes` itself when unchanged. */
export function addVote(votes: PollVote[], vote: PollVote) {
  return votes.some((v) => v.id === vote.id) ? votes : [...votes, vote];
}

/** Removes the vote with `id`. Returns `votes` itself when it isn't held. */
export function removeVote(votes: PollVote[], id: string) {
  return votes.some((v) => v.id === id) ? votes.filter((v) => v.id !== id) : votes;
}

/** Replaces `userId`'s votes on `pollId` with `mine` (the answer of vote_poll, or an optimistic guess). */
export function replaceMyVotes(votes: PollVote[], pollId: string, userId: string, mine: PollVote[]) {
  return [...votes.filter((v) => !(v.poll_id === pollId && v.user_id === userId)), ...mine];
}

/** The option ids `userId` picked on `pollId`. */
export function myChoice(votes: PollVote[], pollId: string, userId: string) {
  return new Set(votes.filter((v) => v.poll_id === pollId && v.user_id === userId).map((v) => v.option_id));
}

/**
 * The choice after tapping `optionId`. Single: the option (switching from the previous one), or none
 * when it was already yours. Multiple: that option toggled.
 */
export function nextChoice(multiple: boolean, current: ReadonlySet<string>, optionId: string): string[] {
  if (!multiple) return current.has(optionId) ? [] : [optionId];
  const next = new Set(current);
  if (next.has(optionId)) next.delete(optionId);
  else next.add(optionId);
  return [...next];
}

export type PollResult = {
  /** Distinct voters (the denominator of every share). */
  voters: number;
  options: { option: PollOption; count: number; percent: number; mine: boolean; userIds: string[] }[];
};

/**
 * Counts per option, in position order: votes / distinct voters (0 when nobody voted). Voters in a
 * block relationship (`hidden`) are left out of the names and the counts.
 */
export function pollResults(poll: Poll, votes: PollVote[], userId: string, hidden?: ReadonlySet<string>): PollResult {
  const held = votes.filter((v) => v.poll_id === poll.id && !hidden?.has(v.user_id));
  const voters = new Set(held.map((v) => v.user_id)).size;
  const options = [...poll.options]
    .sort((a, b) => a.position - b.position)
    .map((option) => {
      const userIds = [...new Set(held.filter((v) => v.option_id === option.id).map((v) => v.user_id))];
      return {
        option,
        count: userIds.length,
        percent: voters === 0 ? 0 : Math.round((userIds.length / voters) * 100),
        mine: userIds.includes(userId),
        userIds,
      };
    });
  return { voters, options };
}

/** Composer rule: a question and at least two different (case-insensitive, trimmed) non-empty options. */
export function pollDraftReady(question: string, options: readonly string[]) {
  const texts = options.map((o) => o.trim()).filter(Boolean);
  return question.trim().length > 0 && new Set(texts.map((o) => o.toLowerCase())).size >= POLL_OPTIONS_MIN;
}

/** Composer fields after typing into field `index`: a new empty field appears when the last one gets text, up to 10. */
export function withOptionText(options: readonly string[], index: number, text: string) {
  const next = options.map((o, i) => (i === index ? text : o));
  if (index === next.length - 1 && text.trim() && next.length < POLL_OPTIONS_MAX) next.push("");
  return next;
}

// --- Loading -------------------------------------------------------------------------------------------

/** Polls of the given messages, then their votes; 100 ids per request. */
export async function loadPolls(supabase: BoolaaClient, messageIds: string[]) {
  const polls: Poll[] = [];
  for (let i = 0; i < messageIds.length; i += POLL_CHUNK) {
    const { data, error } = await supabase.from("polls").select(POLL_COLUMNS).in("message_id", messageIds.slice(i, i + POLL_CHUNK));
    if (error) throw error;
    polls.push(...((data ?? []) as unknown as Poll[]));
  }
  const votes: PollVote[] = [];
  const pollIds = polls.map((p) => p.id);
  for (let i = 0; i < pollIds.length; i += POLL_CHUNK) {
    const { data, error } = await supabase.from("poll_votes").select(VOTE_COLUMNS).in("poll_id", pollIds.slice(i, i + POLL_CHUNK));
    if (error) throw error;
    votes.push(...((data ?? []) as PollVote[]));
  }
  return { polls, votes };
}

function rowsOf(data: unknown, pollId: string, userId: string): PollVote[] {
  if (!Array.isArray(data)) return [];
  return (data as { id: string; option_id: string }[]).map((r) => ({ id: r.id, poll_id: pollId, option_id: r.option_id, user_id: userId }));
}

/**
 * Poll state for the chat. `messageIds` are the poll messages on screen; polls of new ids are loaded as
 * they appear. `bind` adds the poll listeners to the chat's channel (stable, so usable inside its effect).
 */
export function usePolls(opts: {
  supabase: BoolaaClient;
  bubbleId: string;
  messageIds: string[];
  userId: string;
  onError?: (err: unknown) => void;
}) {
  const { supabase, bubbleId, userId } = opts;
  // Polls by message id.
  const [polls, setPolls] = useState<Record<string, Poll>>({});
  const [votes, setVotes] = useState<PollVote[]>([]);
  const pollsRef = useRef<Record<string, Poll>>({});
  const votesRef = useRef<PollVote[]>([]);
  const loaded = useRef(new Set<string>());
  const held = useRef(new Set<string>());
  // Poll ids held (live votes of other polls are ignored). Per poll: the latest vote request, the
  // server's last answer for your choice (what a failure reverts to) and the queue of requests.
  const pollIds = useRef(new Set<string>());
  const inFlight = useRef(new Map<string, number>());
  const confirmed = useRef(new Map<string, PollVote[]>());
  const chains = useRef(new Map<string, Promise<unknown>>());
  const onError = useRef(opts.onError);
  useEffect(() => {
    onError.current = opts.onError;
    votesRef.current = votes;
    pollsRef.current = polls;
    pollIds.current = new Set(Object.values(polls).map((p) => p.id));
  });

  const key = [...new Set(opts.messageIds)].sort().join(",");
  useEffect(() => {
    held.current = new Set(key ? key.split(",") : []);
  }, [key]);

  // A new bubble starts empty.
  useEffect(() => {
    loaded.current = new Set();
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setPolls({});
    setVotes([]);
  }, [bubbleId]);

  const fetchIds = useCallback(
    async (ids: string[], replace: boolean) => {
      if (ids.length === 0) return;
      ids.forEach((id) => loaded.current.add(id));
      try {
        const got = await loadPolls(supabase, ids);
        const gotPolls = new Set(got.polls.map((p) => p.id));
        setPolls((prev) => {
          const next = { ...prev };
          if (replace) ids.forEach((id) => delete next[id]);
          got.polls.forEach((p) => (next[p.message_id] = p));
          return next;
        });
        // Your own rows on a poll with a vote in flight stay as they are (its answer settles them).
        const busy = (v: PollVote) => v.user_id === userId && inFlight.current.has(v.poll_id);
        setVotes((prev) => got.votes.filter((v) => !busy(v)).reduce(addVote, prev.filter((v) => !gotPolls.has(v.poll_id) || busy(v))));
      } catch (err) {
        ids.forEach((id) => loaded.current.delete(id));
        onError.current?.(err);
      }
    },
    [supabase, userId],
  );

  useEffect(() => {
    const ids = key ? key.split(",") : [];
    void fetchIds(
      ids.filter((id) => !loaded.current.has(id)),
      false,
    );
  }, [key, fetchIds]);

  /** Reloads every held poll and its votes (after the channel goes live again). */
  const reload = useCallback(() => fetchIds([...held.current], true), [fetchIds]);

  const bind = useCallback(
    (ch: RealtimeChannel) =>
      ch
        .on("postgres_changes", { event: "UPDATE", schema: "public", table: "polls", filter: `bubble_id=eq.${bubbleId}` }, (p) => {
          const row = p.new as Partial<Poll>;
          const messageId = row.message_id;
          if (!messageId) return;
          setPolls((prev) => {
            const cur = prev[messageId];
            if (!cur || cur.closed_at === (row.closed_at ?? null)) return prev;
            return { ...prev, [messageId]: { ...cur, closed_at: row.closed_at ?? null } };
          });
        })
        .on("postgres_changes", { event: "INSERT", schema: "public", table: "poll_votes", filter: `bubble_id=eq.${bubbleId}` }, (p) => {
          const row = p.new as PollVote;
          if (!pollIds.current.has(row.poll_id)) return;
          // The echo of your own vote while a request is out: its answer is what counts.
          if (row.user_id === userId && inFlight.current.has(row.poll_id)) return;
          setVotes((prev) => addVote(prev, { id: row.id, poll_id: row.poll_id, option_id: row.option_id, user_id: row.user_id }));
        })
        .on("postgres_changes", { event: "DELETE", schema: "public", table: "poll_votes" }, (p) => {
          const id = (p.old as Partial<PollVote>).id;
          if (id) setVotes((prev) => removeVote(prev, id));
        }),
    [bubbleId, userId],
  );

  const markClosed = useCallback((messageId: string, at: string) => {
    setPolls((prev) => {
      const cur = prev[messageId];
      return cur && !cur.closed_at ? { ...prev, [messageId]: { ...cur, closed_at: at } } : prev;
    });
  }, []);

  /**
   * Taps an option: shows the new choice at once and sends the full set. Requests of one poll go out
   * in order and only the latest answer is applied; a failure reverts to the server's last answer.
   */
  const vote = useCallback(
    (poll: Poll, optionId: string) => {
      if (poll.closed_at) return;
      const current = votesRef.current;
      if (!inFlight.current.has(poll.id))
        confirmed.current.set(poll.id, current.filter((v) => v.poll_id === poll.id && v.user_id === userId));
      const ids = nextChoice(poll.multiple, myChoice(current, poll.id, userId), optionId);
      const guess = ids.map((id) => ({ id: `pending:${poll.id}:${id}`, poll_id: poll.id, option_id: id, user_id: userId }));
      const next = replaceMyVotes(current, poll.id, userId, guess);
      votesRef.current = next;
      setVotes(next);
      const seq = (inFlight.current.get(poll.id) ?? 0) + 1;
      inFlight.current.set(poll.id, seq);
      const run = async () => {
        const { data, error } = await supabase.rpc("vote_poll", { p_poll_id: poll.id, p_option_ids: ids });
        if (inFlight.current.get(poll.id) !== seq) {
          // A newer tap is queued; keep this answer in case that one fails.
          if (!error) confirmed.current.set(poll.id, rowsOf(data, poll.id, userId));
          return;
        }
        inFlight.current.delete(poll.id);
        if (error) {
          setVotes((prev) => replaceMyVotes(prev, poll.id, userId, confirmed.current.get(poll.id) ?? []));
          if (String(error.message).toLowerCase().includes("poll closed")) markClosed(poll.message_id, new Date().toISOString());
          onError.current?.(error);
          return;
        }
        const rows = rowsOf(data, poll.id, userId);
        confirmed.current.set(poll.id, rows);
        setVotes((prev) => replaceMyVotes(prev, poll.id, userId, rows));
      };
      const chain = (chains.current.get(poll.id) ?? Promise.resolve()).then(run, run);
      chains.current.set(poll.id, chain);
    },
    [supabase, userId, markClosed],
  );

  /** Closes the poll (creator only). Returns the error, if any. */
  const close = useCallback(
    async (poll: Poll) => {
      const { data, error } = await supabase.rpc("close_poll", { p_poll_id: poll.id });
      if (error) return error;
      markClosed(poll.message_id, (data as string | null) ?? new Date().toISOString());
      return null;
    },
    [supabase, markClosed],
  );

  /** Forgets a poll whose message was deleted (its options and votes are gone too). */
  const dropMessage = useCallback((messageId: string) => {
    const cur = pollsRef.current[messageId];
    if (!cur) return;
    setPolls((prev) => {
      const next = { ...prev };
      delete next[messageId];
      return next;
    });
    setVotes((prev) => (prev.some((v) => v.poll_id === cur.id) ? prev.filter((v) => v.poll_id !== cur.id) : prev));
  }, []);

  return { polls, votes, vote, close, bind, reload, dropMessage };
}

export type Polls = ReturnType<typeof usePolls>;
