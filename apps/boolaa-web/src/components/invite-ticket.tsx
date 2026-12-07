"use client";

import { useState, type ReactNode } from "react";
import { Check, Copy, Link2, Share2 } from "lucide-react";
import { useTranslations } from "next-intl";
import { useBoolaa } from "@/components/boolaa-provider";
import { announce } from "@/lib/a11y";
import { inviteUrl } from "@/lib/invite";

/**
 * The invite "ticket" (design system 6.3): the code and the link `https://boolaa.ro/join/CODE?from=<my first name>`,
 * each with Copy and Share. Used by Settings (which adds "New code" through `actions`) and the Home invite sheet.
 */
export function InviteTicket({
  bubble,
  actions,
  onNotice,
}: {
  bubble: { name: string; invite_code: string };
  /** Extra buttons after Copy link / Share link (Settings: "New code"). */
  actions?: ReactNode;
  /** Shows "Invite text copied" when the browser can't share; without it the ticket shows it itself. */
  onNotice?: (text: string) => void;
}) {
  const t = useTranslations("settings");
  const { profile } = useBoolaa();
  const [copied, setCopied] = useState(false);
  const [linkCopied, setLinkCopied] = useState(false);
  const [ownNotice, setOwnNotice] = useState<string | null>(null);
  const link = inviteUrl(bubble.invite_code, profile?.name);
  // Both Share buttons send the same message: the link (opens the app or the web page) plus the code to type.
  const shareText = t("shareLinkText", { bubble: bubble.name, url: link, code: bubble.invite_code });

  function notice(text: string) {
    if (onNotice) return onNotice(text);
    setOwnNotice(text);
    setTimeout(() => setOwnNotice(null), 2000);
  }

  async function copy(text: string, done: (v: boolean) => void) {
    await navigator.clipboard?.writeText(text).catch(() => undefined);
    done(true);
    announce(t("copied"));
    setTimeout(() => done(false), 1500);
  }

  async function share(text: string) {
    if (navigator.share) {
      await navigator.share({ title: t("shareTitle"), text }).catch(() => undefined);
    } else {
      await navigator.clipboard?.writeText(text).catch(() => undefined);
      notice(t("inviteCopied"));
    }
  }

  return (
    <div
      className="hue-grape flex flex-wrap items-center gap-3 rounded-card border-[1.5px] border-dashed bg-hue-wash p-4 sm:p-5"
      style={{ borderColor: "color-mix(in srgb, var(--h-ink) 45%, transparent)" }}
      data-testid="invite-ticket"
    >
      <div className="min-w-0 basis-full sm:basis-auto sm:flex-1">
        <h2 className="font-display text-xs font-black uppercase tracking-wide text-hue-ink">{t("inviteCode")}</h2>
        <code className="block font-display text-[28px] font-black tracking-[3px] text-hue-ink" data-testid="invite-code">
          {bubble.invite_code}
        </code>
      </div>
      <button type="button" onClick={() => void copy(bubble.invite_code, setCopied)} className={`btn h-11 px-4 text-sm ${copied ? "hue-mint fill-hue" : "bg-brand/15 text-brand-ink"}`}>
        {copied ? <Check size={16} strokeWidth={3} className="anim-pop" /> : <Copy size={16} strokeWidth={2.6} />} {copied ? t("copied") : t("copy")}
      </button>
      <button type="button" onClick={() => void share(shareText)} className="btn-primary h-11 px-4 text-sm" data-testid="share-invite">
        <Share2 size={16} strokeWidth={2.6} /> {t("share")}
      </button>
      {/* Invite link: https://boolaa.ro/join/CODE?from=Ana (opens the app when installed). */}
      <div className="min-w-0 basis-full border-t border-dashed pt-3" style={{ borderColor: "color-mix(in srgb, var(--h-ink) 30%, transparent)" }}>
        <h3 className="font-display text-xs font-black uppercase tracking-wide text-hue-ink">{t("inviteLink")}</h3>
        <p className="truncate font-mono text-sm text-hue-ink" data-testid="invite-link">
          {link}
        </p>
        <div className="mt-2 flex flex-wrap gap-2">
          <button type="button" onClick={() => void copy(link, setLinkCopied)} className={`btn h-10 px-3.5 text-sm ${linkCopied ? "hue-mint fill-hue" : "bg-brand/15 text-brand-ink"}`} data-testid="copy-invite-link">
            {linkCopied ? <Check size={16} strokeWidth={3} className="anim-pop" /> : <Link2 size={16} strokeWidth={2.6} />} {linkCopied ? t("copied") : t("copyLink")}
          </button>
          <button type="button" onClick={() => void share(shareText)} className="btn h-10 bg-brand/15 px-3.5 text-sm text-brand-ink" data-testid="share-invite-link">
            <Share2 size={16} strokeWidth={2.6} /> {t("shareLink")}
          </button>
          {actions}
        </div>
      </div>
      {ownNotice && (
        <p role="status" className="basis-full text-sm font-semibold text-hue-ink">
          {ownNotice}
        </p>
      )}
    </div>
  );
}
