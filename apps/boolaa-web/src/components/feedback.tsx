"use client";

import { useState, type FormEvent } from "react";
import { ChevronRight, MessageSquareHeart } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { useBoolaa } from "@/components/boolaa-provider";
import { ErrorText, Modal } from "@/components/ui";
import { FeatureBadge } from "@/components/orb";
import { announce } from "@/lib/a11y";
import { cx } from "@/lib/utils";
import { useErrorText } from "@/i18n/errors";

export const FEEDBACK_MAX = 4000;
type Kind = "problem" | "idea";

/**
 * Settings → "Send feedback" (docs/boolaa-spec.md, "Send feedback"): a row that opens a form and inserts
 * into `feedback`. Clients can't read the table back, so the insert asks for no returned row.
 */
export function FeedbackRow({ onSent }: { onSent: (text: string) => void }) {
  const t = useTranslations("feedback");
  const locale = useLocale();
  const { supabase, bubble } = useBoolaa();
  const errorText = useErrorText();
  const [open, setOpen] = useState(false);
  const [kind, setKind] = useState<Kind>("problem");
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  function close() {
    setOpen(false);
    setError(null);
  }

  async function send(e: FormEvent) {
    e.preventDefault();
    const text = message.trim();
    if (!text || busy) return;
    setBusy(true);
    setError(null);
    const { error } = await supabase.from("feedback").insert({
      kind,
      message: text.slice(0, FEEDBACK_MAX),
      platform: "web",
      app_version: "web",
      locale: locale.slice(0, 16),
      device: navigator.userAgent.slice(0, 120),
      bubble_id: bubble?.id ?? null,
    });
    setBusy(false);
    if (error) return setError(errorText(error));
    setMessage("");
    setKind("problem");
    close();
    announce(t("thanks"));
    onSent(t("thanks"));
  }

  const left = FEEDBACK_MAX - message.length;
  return (
    <>
      <button type="button" onClick={() => setOpen(true)} className="card press flex min-h-14 w-full items-center gap-3 rounded-[20px] px-4 py-2.5 text-left" data-testid="settings-feedback">
        <FeatureBadge hue="pink" size={34}>
          <MessageSquareHeart size={18} strokeWidth={2.6} />
        </FeatureBadge>
        <span className="min-w-0 flex-1">
          <span className="block font-medium">{t("row")}</span>
          <span className="block text-sm text-muted">{t("rowHint")}</span>
        </span>
        <ChevronRight size={18} className="text-muted" />
      </button>
      <Modal open={open} onClose={close} title={t("title")}>
        <form onSubmit={send} className="space-y-4" data-testid="feedback-sheet">
          <div className="grid grid-cols-2 rounded-full bg-field p-1">
            {(["problem", "idea"] as const).map((k) => (
              <button
                key={k}
                type="button"
                aria-pressed={kind === k}
                data-testid={`feedback-kind-${k}`}
                onClick={() => setKind(k)}
                className={cx("hue-pink min-h-10 rounded-full px-2 text-[15px] font-bold transition-[background,color,box-shadow] duration-300", kind === k ? "fill-hue" : "text-muted hover:text-fg")}
              >
                {t(k)}
              </button>
            ))}
          </div>
          <div>
            <label className="sr-only" htmlFor="feedback-message">
              {t(kind)}
            </label>
            <textarea
              id="feedback-message"
              className="input min-h-36"
              value={message}
              maxLength={FEEDBACK_MAX}
              placeholder={kind === "problem" ? t("placeholderProblem") : t("placeholderIdea")}
              onChange={(e) => setMessage(e.target.value)}
              data-testid="feedback-message"
            />
            {left <= 200 && <p className="mt-1 text-right text-xs text-muted">{left}</p>}
          </div>
          <p className="text-sm text-muted">{t("note")}</p>
          <ErrorText>{error}</ErrorText>
          <button type="submit" className="btn-primary hue-pink min-h-[54px] w-full text-[17px]" disabled={busy || !message.trim()} data-testid="feedback-send">
            {busy ? t("sending") : t("send")}
          </button>
        </form>
      </Modal>
    </>
  );
}
