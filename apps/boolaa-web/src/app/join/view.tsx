"use client";

import { useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { useTranslations } from "next-intl";
import { AuthCard } from "@/components/auth-card";
import { ErrorText } from "@/components/ui";
import { invitePath, isPlausibleInviteCode, normalizeInviteCode } from "@/lib/invite";

/** /join: one field for the invite code; /join/CODE then handles sign-in, the preview and the request. */
export default function EnterCodePage() {
  const t = useTranslations("invite");
  const tc = useTranslations("createJoin");
  const ta = useTranslations("auth");
  const router = useRouter();
  const [code, setCode] = useState("");
  const [error, setError] = useState<string | null>(null);

  function submit(e: FormEvent) {
    e.preventDefault();
    const normalized = normalizeInviteCode(code);
    if (!isPlausibleInviteCode(normalized)) return setError(t("enterInvalid"));
    router.push(invitePath(normalized));
  }

  return (
    <AuthCard title={t("enterTitle")} subtitle={t("enterBody")}>
      <form onSubmit={submit} className="space-y-4" data-testid="join-enter">
        <div>
          <label className="label" htmlFor="join-code">
            {tc("inviteCode")}
          </label>
          <input
            id="join-code"
            className="input text-center font-display text-[22px] font-black uppercase tracking-[3px]"
            value={code}
            onChange={(e) => {
              setCode(e.target.value.toUpperCase());
              setError(null);
            }}
            autoComplete="off"
            autoCapitalize="characters"
            spellCheck={false}
            maxLength={40}
            autoFocus
            data-testid="join-code"
          />
        </div>
        <ErrorText>{error}</ErrorText>
        <button type="submit" className="btn-primary min-h-[54px] w-full text-[17px]" disabled={!code.trim()} data-testid="join-continue">
          {ta("continue")}
        </button>
      </form>
    </AuthCard>
  );
}
