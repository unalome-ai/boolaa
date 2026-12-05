import { SITE_URL } from "@/lib/site";

/**
 * Invite links (docs/boolaa-spec.md, "Invite links"): https://boolaa.ro/join/CODE, where CODE is the
 * bubble's invite code, plus `?from=<first name>` of whoever shared it. The apps open /join/* (universal links / App Links, lib/app-links.ts).
 */

/** Remembers the code while a signed-out visitor signs in or registers (email confirmation may take a while). */
export const PENDING_INVITE_COOKIE = "boolaa_invite";

/** Same as public.normalize_invite_code: upper-case, letters and digits only. */
export function normalizeInviteCode(raw: string): string {
  return raw.replace(/[^A-Za-z0-9]/g, "").toUpperCase();
}

/** 4-32 letters/digits after normalising; anything else can't be a code. */
export function isPlausibleInviteCode(code: string): boolean {
  return /^[A-Z0-9]{4,32}$/.test(code);
}

export function invitePath(code: string): string {
  return `/join/${encodeURIComponent(normalizeInviteCode(code))}`;
}

/** Longest inviter name a link carries or shows. */
const INVITER_MAX = 30;

/**
 * The inviter's name as it travels in `?from=`: trimmed, control and invisible format characters (bidi overrides,
 * zero-width spaces; the emoji joiner stays) dropped, whitespace collapsed,
 * at most 30 characters; null when nothing is left. Only a label (anyone can edit a link), always shown as text.
 */
export function cleanInviter(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const name = raw.replace(/\p{Cc}/gu, " ").replace(/(?!\u200d)\p{Cf}/gu, "").replace(/\s+/g, " ").trim();
  return name ? Array.from(name).slice(0, INVITER_MAX).join("").trim() : null;
}

/** The first word of a profile name, for `?from=`. */
export function inviterFirstName(profileName: string | null | undefined): string | null {
  return cleanInviter(profileName?.trim().split(/\s+/)[0]);
}

/**
 * Absolute link to share. Always the public site (the apps only claim boolaa.ro links). With the sharer's
 * first name, `?from=Ana` lets the invite page say who sent it.
 */
export function inviteUrl(code: string, fromName?: string | null): string {
  const from = inviterFirstName(fromName);
  return `${SITE_URL}${invitePath(code)}${from ? `?from=${encodeURIComponent(from)}` : ""}`;
}

/** "/login?next=/join/CODE" and friends: where to go after sign-in. */
export function withNext(path: string, next: string | null): string {
  return next ? `${path}?next=${encodeURIComponent(next)}` : path;
}

const JUST_CREATED_KEY = "boolaa_invite_new";

/** After create_bubble: Home opens the invite sheet once for this bubble (this tab only). */
export function markJustCreated(bubbleId: string) {
  try {
    sessionStorage.setItem(JUST_CREATED_KEY, bubbleId);
  } catch {
    /* storage blocked: no automatic sheet, the Invite button is still there */
  }
}

/** True once for the bubble just created, then forgotten. */
export function takeJustCreated(bubbleId: string): boolean {
  try {
    if (sessionStorage.getItem(JUST_CREATED_KEY) !== bubbleId) return false;
    sessionStorage.removeItem(JUST_CREATED_KEY);
    return true;
  } catch {
    return false;
  }
}
