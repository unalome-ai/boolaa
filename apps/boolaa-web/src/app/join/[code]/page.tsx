import type { Metadata } from "next";
import { getTranslations } from "next-intl/server";
import { pageUrls } from "@/lib/site";
import { cleanInviter, invitePath } from "@/lib/invite";
import JoinPage from "./view";

/**
 * Invite link landing (docs/boolaa-spec.md, "Invite links"). Link previews (WhatsApp, iMessage)
 * get a generic title only: the bubble's name is shown to signed-in, verified users, via
 * get_invite_preview. Never indexed. og:url must be this exact invite (code and `from`): chat apps open
 * og:url when the preview card is tapped, so a bare "/join" there sent people to a 404.
 */
type Props = { params: Promise<{ code: string }>; searchParams: Promise<{ from?: string | string[] }> };

export async function generateMetadata({ params, searchParams }: Props): Promise<Metadata> {
  const [t, tm, { code }, { from }] = await Promise.all([getTranslations("invite"), getTranslations("meta"), params, searchParams]);
  const path = invitePath(code);
  const inviter = cleanInviter(typeof from === "string" ? from : null);
  const urls = pageUrls(path);
  urls.openGraph = { ...urls.openGraph, url: inviter ? `${path}?from=${encodeURIComponent(inviter)}` : path };
  return {
    title: t("title"),
    description: tm("description"),
    robots: { index: false, follow: false },
    alternates: urls.alternates,
    openGraph: { ...urls.openGraph, title: `${t("title")} · Boolaa`, description: tm("description") },
  };
}

export default async function Page({ params, searchParams }: Props) {
  const [{ code }, { from }] = await Promise.all([params, searchParams]);
  return <JoinPage code={code} from={typeof from === "string" ? from : undefined} />;
}
