import type { Metadata } from "next";
import { getTranslations } from "next-intl/server";
import { pageUrls } from "@/lib/site";
import EnterCodePage from "./view";

/** /join without a code (docs/boolaa-spec.md, "Invite links"): type the invite code, then /join/CODE. Never indexed. */
export async function generateMetadata(): Promise<Metadata> {
  const [t, tm] = await Promise.all([getTranslations("invite"), getTranslations("meta")]);
  const urls = pageUrls("/join");
  return {
    title: t("enterTitle"),
    description: tm("description"),
    robots: { index: false, follow: false },
    alternates: urls.alternates,
    openGraph: { ...urls.openGraph, title: `${t("enterTitle")} · Boolaa`, description: tm("description") },
  };
}

export default function Page() {
  return <EnterCodePage />;
}
