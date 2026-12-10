"use client";

import { useState, type FormEvent } from "react";
import { Check, ChartNoAxesColumn, X } from "lucide-react";
import { useTranslations } from "next-intl";
import { useBoolaa } from "@/components/boolaa-provider";
import { Avatar, ErrorText, Modal } from "@/components/ui";
import { useErrorText } from "@/i18n/errors";
import { hueClass, type Hue } from "@/lib/hue";
import {
  POLL_OPTION_MAX,
  POLL_OPTIONS_MIN,
  POLL_QUESTION_MAX,
  pollDraftReady,
  pollResults,
  withOptionText,
  type Poll,
  type Polls,
} from "@/lib/polls";
import type { Author } from "@/lib/types";
import { cx } from "@/lib/utils";

/** The composer's "Poll" button (bar-chart icon) next to the photo button. */
export function PollButton({ onClick, disabled }: { onClick: () => void; disabled?: boolean }) {
  const t = useTranslations("polls");
  return (
    <button
      type="button"
      onClick={onClick}
      aria-label={t("button")}
      title={t("button")}
      aria-haspopup="dialog"
      data-testid="chat-poll"
      disabled={disabled}
      className="press-round hue-grape flex h-12 w-12 shrink-0 items-center justify-center rounded-full bg-card text-hue-ink shadow-soft"
    >
      <ChartNoAxesColumn size={22} strokeWidth={2.6} />
    </button>
  );
}

/**
 * "New poll" sheet: question, 2-10 options (a new empty field appears when the last one gets text, each
 * removable while more than 2 remain), "Allow multiple answers", "Send poll". Keeps its text if sending fails.
 */
export function PollSheet({
  open,
  onClose,
  hue,
  onSent,
}: {
  open: boolean;
  onClose: () => void;
  hue: Hue;
  /** The new poll's message id (it also arrives through the chat channel). */
  onSent: (messageId: string) => void;
}) {
  const t = useTranslations("polls");
  const { supabase, bubble } = useBoolaa();
  const errorText = useErrorText();
  const [question, setQuestion] = useState("");
  const [options, setOptions] = useState<string[]>(["", ""]);
  const [multiple, setMultiple] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const ready = pollDraftReady(question, options);

  function close() {
    setError(null);
    onClose();
  }

  async function send(e: FormEvent) {
    e.preventDefault();
    if (!ready || busy || !bubble) return;
    setBusy(true);
    setError(null);
    const { data, error } = await supabase.rpc("create_poll", {
      p_bubble_id: bubble.id,
      p_question: question.trim(),
      p_options: options.map((o) => o.trim()).filter(Boolean),
      p_multiple: multiple,
    });
    setBusy(false);
    if (error) return setError(errorText(error));
    setQuestion("");
    setOptions(["", ""]);
    setMultiple(false);
    close();
    const id = (data as { message_id?: string } | null)?.message_id;
    if (id) onSent(id);
  }

  return (
    <Modal open={open} onClose={close} title={t("newTitle")}>
      <form onSubmit={send} className="space-y-4" data-testid="poll-sheet">
        <div>
          <label htmlFor="poll-question" className="mb-1.5 block font-display text-sm font-bold">
            {t("question")}
          </label>
          <input
            id="poll-question"
            className="input"
            value={question}
            maxLength={POLL_QUESTION_MAX}
            placeholder={t("questionPlaceholder")}
            onChange={(e) => setQuestion(e.target.value)}
            data-testid="poll-question"
            autoComplete="off"
          />
        </div>
        <fieldset>
          <legend className="mb-1.5 block font-display text-sm font-bold">{t("options")}</legend>
          <ul className="space-y-2">
            {options.map((o, i) => {
              const n = i + 1;
              return (
                <li key={i} className="flex items-center gap-2">
                  <input
                    className="input"
                    value={o}
                    maxLength={POLL_OPTION_MAX}
                    placeholder={t("optionPlaceholder", { n })}
                    aria-label={t("optionPlaceholder", { n })}
                    onChange={(e) => setOptions((prev) => withOptionText(prev, i, e.target.value))}
                    data-testid={`poll-option-${n}`}
                    autoComplete="off"
                  />
                  {options.length > POLL_OPTIONS_MIN && (
                    <button
                      type="button"
                      onClick={() => setOptions((prev) => prev.filter((_, k) => k !== i))}
                      aria-label={t("removeOption", { n })}
                      title={t("removeOption", { n })}
                      data-testid={`poll-option-remove-${n}`}
                      className="press-round flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-field text-muted hover:text-fg"
                    >
                      <X size={16} strokeWidth={2.6} />
                    </button>
                  )}
                </li>
              );
            })}
          </ul>
        </fieldset>
        <div className="flex items-center gap-3">
          <span id="poll-multiple-label" className="min-w-0 flex-1 font-medium">
            {t("multiple")}
          </span>
          <button
            type="button"
            role="switch"
            aria-checked={multiple}
            aria-labelledby="poll-multiple-label"
            onClick={() => setMultiple((m) => !m)}
            data-testid="poll-multiple"
            className={cx("relative h-7 w-12 shrink-0 rounded-full transition-colors", multiple ? "bg-brand" : "bg-field ring-1 ring-line")}
          >
            <span
              aria-hidden
              className={cx(
                "absolute top-0.5 h-6 w-6 rounded-full bg-white shadow-soft transition-[left] motion-reduce:transition-none",
                multiple ? "left-[22px]" : "left-0.5",
              )}
            />
          </button>
        </div>
        <ErrorText>{error}</ErrorText>
        <button type="submit" className={cx("btn-primary min-h-[54px] w-full text-[17px]", hueClass(hue))} disabled={busy || !ready} data-testid="poll-send">
          {t("send")}
        </button>
      </form>
    </Modal>
  );
}

/**
 * A poll message: label, question, one row per option (check mark, text, count, a bar filled to the
 * option's share of the voters), and the vote summary. Options vote (optimistically); counts and the
 * summary open the Votes sheet. A closed poll shows its results and takes no votes.
 */
export function PollCard({
  poll,
  state,
  mine,
  onShowVotes,
}: {
  poll: Poll;
  state: Polls;
  mine: boolean;
  onShowVotes: (poll: Poll) => void;
}) {
  const t = useTranslations("polls");
  const { userId, blocked } = useBoolaa();
  const result = pollResults(poll, state.votes, userId, blocked);
  const closed = !!poll.closed_at;
  const label = [t("label"), poll.multiple ? t("labelMultiple") : null, closed ? t("closed") : null].filter(Boolean).join(" · ");
  const summary = result.voters === 0 ? t("noVotes") : t("votes", { count: result.voters });
  // On my (filled) bubble the bars are drawn in the text colour; on others' in the feature colour (grape).
  const track = mine ? "bg-[color-mix(in_srgb,var(--h-on)_10%,transparent)]" : "hue-grape bg-hue/10";
  const bar = (selected: boolean) =>
    mine
      ? selected
        ? "bg-[color-mix(in_srgb,var(--h-on)_34%,transparent)]"
        : "bg-[color-mix(in_srgb,var(--h-on)_18%,transparent)]"
      : selected
        ? "hue-grape bg-hue/45"
        : "hue-grape bg-hue/20";
  return (
    <div className="space-y-2.5 px-4 py-3" data-testid="chat-poll-card" data-poll-id={poll.id} data-closed={closed}>
      <p className={cx("flex items-center gap-1.5 text-xs font-bold", mine ? "opacity-85" : "text-muted")} data-testid="poll-label">
        <ChartNoAxesColumn size={14} strokeWidth={2.8} aria-hidden />
        {label}
      </p>
      <p className="font-display text-[17px] font-extrabold leading-snug" data-testid="poll-question-text">
        {poll.question}
      </p>
      <div role={poll.multiple ? "group" : "radiogroup"} aria-label={poll.question} className="space-y-1.5">
        {result.options.map(({ option, count, percent, mine: selected }) => {
          const a11y = t("optionA11y", { option: option.text, count, percent }) + (selected ? `, ${t("selected")}` : "");
          return (
            <div
              key={option.id}
              data-testid="poll-option"
              data-option-id={option.id}
              data-selected={selected}
              data-count={count}
              className={cx("relative flex min-h-11 items-stretch overflow-hidden rounded-[14px]", track)}
            >
              <span
                aria-hidden
                data-testid="poll-option-bar"
                className={cx("absolute inset-y-0 left-0 rounded-[14px] transition-[width] duration-300 motion-reduce:transition-none", bar(selected))}
                style={{ width: `${percent}%` }}
              />
              <button
                type="button"
                role={poll.multiple ? "checkbox" : "radio"}
                aria-checked={selected}
                aria-label={a11y}
                aria-disabled={closed || undefined}
                disabled={closed}
                onClick={() => state.vote(poll, option.id)}
                data-testid="poll-option-vote"
                className="press relative flex min-w-0 flex-1 items-center gap-2.5 py-2 pl-3 text-left text-[15px] font-semibold disabled:cursor-default"
              >
                <span
                  aria-hidden
                  className={cx(
                    "flex h-5 w-5 shrink-0 items-center justify-center border-2",
                    poll.multiple ? "rounded-[6px]" : "rounded-full",
                    selected
                      ? mine
                        ? "border-[var(--h-on)] bg-[var(--h-on)] text-[var(--h)]"
                        : "hue-grape border-hue bg-hue text-hue-on"
                      : "border-current opacity-60",
                  )}
                >
                  {selected && <Check size={13} strokeWidth={3.4} />}
                </span>
                <span className="min-w-0 flex-1 wrap-anywhere">{option.text}</span>
              </button>
              <button
                type="button"
                onClick={() => onShowVotes(poll)}
                aria-label={`${t("votes", { count })}, ${t("showVoters")}`}
                title={t("showVoters")}
                data-testid="poll-option-count"
                className="press relative min-w-11 shrink-0 px-3 text-right font-display text-sm font-extrabold tabular-nums"
              >
                {count}
              </button>
            </div>
          );
        })}
      </div>
      <button
        type="button"
        onClick={() => onShowVotes(poll)}
        aria-label={`${summary}, ${t("showVoters")}`}
        data-testid="poll-summary"
        data-voters={result.voters}
        className={cx("press block text-left text-sm font-bold underline-offset-2 hover:underline", mine ? "opacity-90" : "text-muted")}
      >
        {summary}
        {closed && <span data-testid="poll-closed"> · {t("pollClosed")}</span>}
      </button>
    </div>
  );
}

/** "Votes": each option with the avatars and names of who picked it (yours as "You"). */
export function PollVotesSheet({
  poll,
  state,
  authors,
  onClose,
}: {
  poll: Poll | null;
  state: Polls;
  authors: Record<string, Author>;
  onClose: () => void;
}) {
  const t = useTranslations("polls");
  const tc = useTranslations("common");
  const { userId, profile, blocked } = useBoolaa();
  // The live poll (closing or votes may change while the sheet is open).
  const current = poll ? (Object.values(state.polls).find((p) => p.id === poll.id) ?? poll) : null;
  const result = current ? pollResults(current, state.votes, userId, blocked) : null;
  return (
    <Modal open={!!current} onClose={onClose} title={t("votesTitle")}>
      {current && result && (
        <div className="space-y-4" data-testid="poll-votes-sheet">
          <p className="font-display font-bold">{current.question}</p>
          {result.options.map(({ option, count, userIds }) => (
            <section key={option.id} data-testid="poll-votes-option" data-option-id={option.id} className="card rounded-[20px] p-3">
              <h3 className="flex items-center gap-2 font-display font-bold">
                <span className="min-w-0 flex-1 wrap-anywhere">{option.text}</span>
                <span className="text-sm text-muted tabular-nums">{t("votes", { count })}</span>
              </h3>
              {userIds.length === 0 ? (
                <p className="mt-1 text-sm text-muted">{t("noVotesOption")}</p>
              ) : (
                <ul className="mt-2 space-y-2">
                  {userIds.map((id) => {
                    const who = id === userId ? (profile ?? authors[id]) : authors[id];
                    const name = id === userId ? t("you") : (who?.name ?? tc("someone"));
                    return (
                      <li key={id} className="flex items-center gap-2.5" data-testid="poll-voter" data-user-id={id}>
                        <Avatar name={who?.name} id={id} src={who?.avatar} size={30} decorative />
                        <span className="font-medium" data-testid="poll-voter-name">{name}</span>
                      </li>
                    );
                  })}
                </ul>
              )}
            </section>
          ))}
        </div>
      )}
    </Modal>
  );
}
