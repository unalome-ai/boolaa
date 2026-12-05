"use client";

import { Check, Clock, X } from "lucide-react";
import { useTranslations } from "next-intl";
import { Avatar } from "@/components/ui";
import { useFormat } from "@/i18n/format";
import type { JoinRequest } from "@/lib/types";

/** Strict majority of the current members, as in try_admit_join_request. */
export const approvalsNeeded = (memberCount: number) => Math.floor(memberCount / 2) + 1;

/** Only votes from current members count (votes of people who left are discarded). */
export const countedVotes = (r: JoinRequest, memberIds: Set<string>) => r.approver_ids.filter((id) => memberIds.has(id)).length;

/** One pending join request with its vote progress and Approve / Reject (Settings and Home). */
export function JoinRequestCard({
  request: r,
  userId,
  memberIds,
  maxSize,
  onApprove,
  onReject,
}: {
  request: JoinRequest;
  userId: string;
  memberIds: Set<string>;
  maxSize: number;
  onApprove: () => void;
  onReject: () => void;
}) {
  const t = useTranslations("settings");
  const tc = useTranslations("common");
  const fmt = useFormat();
  const approved = r.approver_ids.includes(userId);
  const count = countedVotes(r, memberIds);
  const needed = approvalsNeeded(memberIds.size);
  const waiting = memberIds.size >= maxSize && count >= needed;
  return (
    <li className="card flex flex-wrap items-center gap-3 p-4" data-testid="join-request">
      <Avatar name={r.user?.name} id={r.user_id} src={r.user?.avatar} size={44} decorative />
      <div className="min-w-0 flex-1">
        <p className="font-semibold">{r.user?.name ?? tc("someone")}</p>
        <p className="text-sm text-muted">
          <span data-testid="approvals-progress">{t("approvalsProgress", { count, needed })}</span> · {fmt.relative(r.created_at)}
        </p>
        {waiting && (
          <p className="hue-sunny mt-1.5 inline-flex items-center gap-1 rounded-full bg-hue-wash px-2.5 py-0.5 font-display text-sm font-bold text-hue-ink" data-testid="waiting-spot">
            <Clock size={14} /> {t("waitingForSpot")}
          </p>
        )}
      </div>
      <div className="flex w-full justify-end gap-2 sm:w-auto">
        {approved ? (
          <span className="chip hue-mint bg-hue-wash text-hue-ink">
            <Check size={15} /> {t("youApproved")}
          </span>
        ) : (
          <button type="button" onClick={onApprove} className="btn-primary hue-mint px-4 py-2 text-sm" data-testid="approve">
            <Check size={16} /> {t("approve")}
          </button>
        )}
        <button type="button" onClick={onReject} className="btn-danger px-4 py-2 text-sm">
          <X size={16} /> {t("reject")}
        </button>
      </div>
    </li>
  );
}
