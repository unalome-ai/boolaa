"use client";

import Link from "next/link";
import { useCallback, useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { CalendarDays, Link2, MessagesSquare, Tag, UserPlus, UtensilsCrossed } from "lucide-react";
import { FeatureBadge } from "@/components/orb";
import { hueClass, hueFor, type Hue } from "@/lib/hue";
import { useBoolaa, useBubble } from "@/components/boolaa-provider";
import { Avatar, EmptyState, ErrorText, Img, Modal, PageLoader, SectionTitle, StatusBadge } from "@/components/ui";
import { InviteTicket } from "@/components/invite-ticket";
import { takeJustCreated } from "@/lib/invite";
import { STICKER_TILT } from "@/lib/brand";
import { useWelcomeCheer } from "@/components/cheer";
import { AUTHOR, type Author, type JoinRequest, type Row } from "@/lib/types";
import { JoinRequestCard } from "@/components/join-request-card";
import { UnreadBadge } from "@/components/app-shell";
import { useChatUnread } from "@/components/chat-unread";
import { liveChannel } from "@/lib/realtime";
import { useConnectivity } from "@/lib/connectivity";
import { useErrorText } from "@/i18n/errors";
import { foodVisible } from "@/lib/food-expiry";
import { useTranslations } from "next-intl";
import { useFormat } from "@/i18n/format";
import { PushCard } from "@/components/notification-settings";
import { LoadError, StaleNotice, useCachedState, useResilientLoad } from "@/components/offline";
import { POLL_PREFIX } from "@/lib/polls";

type FeedItem = {
  key: string;
  at: string;
  href: string;
  kind: "chat" | "food" | "market" | "event" | "link";
  icon: ReactNode;
  author: Author | null;
  body: ReactNode;
  /** Chat: the bubble's unread messages. */
  badge?: number;
};

const LIMIT = 5;

const KIND_HUE: Record<FeedItem["kind"], Hue> = { chat: "grape", food: "tangerine", market: "mint", event: "coral", link: "sky" };

type FeedData = {
  chat: (Pick<Row<"chat_messages">, "id" | "content" | "image_path" | "created_at" | "kind"> & { sender: Author | null })[];
  food: (Pick<Row<"food_posts">, "id" | "image" | "description" | "created_at" | "expires_at" | "availability"> & { user: Author | null })[];
  market: (Pick<Row<"market_items">, "id" | "image" | "title" | "status" | "created_at"> & { owner: Author | null })[];
  events: (Pick<Row<"events">, "id" | "title" | "datetime" | "location" | "rsvp_list" | "created_at"> & {
    creator: Author | null;
  })[];
  links: (Pick<Row<"shared_links">, "id" | "url" | "title" | "tags" | "created_at"> & { user: Author | null })[];
  // Optional so a cache written before they existed still loads.
  requests?: JoinRequest[];
  memberIds?: string[];
};

export default function HomePage() {
  const { supabase, profile, userId } = useBoolaa();
  const { counts } = useChatUnread();
  const { generation } = useConnectivity();
  const errorText = useErrorText();
  const [error, setError] = useState<string | null>(null);
  const bubble = useBubble();
  const t = useTranslations();
  const fmt = useFormat();
  // The last view shows at once (also offline); the load below refreshes it.
  const [data, setData] = useCachedState<FeedData>(`home.${bubble.id}`);
  // Just admitted to this bubble: the cheering mascot says so once (design-system 8.4).
  useWelcomeCheer(bubble.id, t("cheer.joined", { bubble: bubble.name }), hueFor(bubble.id));

  const load = useCallback(async () => {
    const now = new Date().toISOString();
    const [chat, food, market, events, links, requests, members] = await Promise.all([
      // Chat is one card: the newest message, with the unread count on it.
      supabase
        .from("chat_messages")
        .select(`id, content, image_path, created_at, kind, sender:users!sender_id(${AUTHOR})`)
        .eq("bubble_id", bubble.id)
        .is("deleted_at", null)
        .order("created_at", { ascending: false })
        .limit(1),
      supabase
        .from("food_posts")
        .select(`id, image, description, created_at, expires_at, availability, user:users!user_id(${AUTHOR})`)
        .eq("bubble_id", bubble.id)
        // Handed-over food is never shown (expired food is hidden by RLS).
        .neq("availability", "taken")
        .gt("expires_at", now)
        .order("created_at", { ascending: false })
        .limit(LIMIT),
      supabase
        .from("market_items")
        .select(`id, image, title, status, created_at, owner:users!owner_id(${AUTHOR})`)
        .eq("bubble_id", bubble.id)
        .order("created_at", { ascending: false })
        .limit(LIMIT),
      supabase
        .from("events")
        .select(`id, title, datetime, location, rsvp_list, created_at, creator:users!creator_id(${AUTHOR})`)
        .eq("bubble_id", bubble.id)
        .gte("datetime", now)
        .order("datetime", { ascending: true })
        .limit(LIMIT),
      supabase
        .from("shared_links")
        .select(`id, url, title, tags, created_at, user:users!user_id(${AUTHOR})`)
        .eq("bubble_id", bubble.id)
        .order("created_at", { ascending: false })
        .limit(LIMIT),
      // Join requests waiting for my vote, and the members whose votes count.
      supabase.from("join_requests").select(`*, user:users!user_id(${AUTHOR})`).eq("bubble_id", bubble.id).order("created_at", { ascending: true }),
      supabase.from("bubble_members").select("user_id").eq("bubble_id", bubble.id).eq("approved", true),
    ]);
    // All or nothing: a half-loaded feed would look like missing content.
    if (chat.error || food.error || market.error || events.error || links.error || requests.error || members.error) return false;
    setData({
      chat: chat.data ?? [],
      food: food.data ?? [],
      market: market.data ?? [],
      events: events.data ?? [],
      links: links.data ?? [],
      requests: requests.data ?? [],
      memberIds: (members.data ?? []).map((m) => m.user_id),
    });
    return true;
  }, [supabase, bubble.id, setData]);
  const sync = useResilientLoad(load);

  // Requests and votes arrive live (and members joining or leaving change the progress).
  const requestKey = (data?.requests ?? []).map((r) => r.id).join(",");
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const reload = () => {
      clearTimeout(timer);
      timer = setTimeout(() => void load(), 150);
    };
    const inBubble = `bubble_id=eq.${bubble.id}`;
    const known = new Set(requestKey.split(","));
    const unsubscribe = liveChannel(supabase, `home:${bubble.id}`, (ch) =>
      ch
        .on("postgres_changes", { event: "INSERT", schema: "public", table: "join_requests", filter: inBubble }, reload)
        .on("postgres_changes", { event: "UPDATE", schema: "public", table: "join_requests", filter: inBubble }, reload)
        .on("postgres_changes", { event: "DELETE", schema: "public", table: "join_requests" }, (p) => {
          if (known.has((p.old as { id?: string }).id ?? "")) reload();
        })
        .on("postgres_changes", { event: "INSERT", schema: "public", table: "bubble_members", filter: inBubble }, reload)
        .on("postgres_changes", { event: "DELETE", schema: "public", table: "bubble_members" }, (p) => {
          if ((p.old as { bubble_id?: string }).bubble_id === bubble.id) reload();
        }),
      // Live again (also after a reconnect): catch up on changes made meanwhile.
      (ready) => ready && reload(),
    );
    return () => {
      clearTimeout(timer);
      unsubscribe();
    };
  }, [load, supabase, bubble.id, requestKey, generation]);

  // A new message (the unread count moves) refreshes the chat card.
  const unread = counts[bubble.id]?.unread ?? 0;
  const lastUnread = useRef(unread);
  useEffect(() => {
    if (unread > lastUnread.current) void load();
    lastUnread.current = unread;
  }, [unread, load]);

  // Invite sheet: the hero's Invite button, and once on its own right after creating the bubble.
  const [inviteOpen, setInviteOpen] = useState(false);
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect
    if (takeJustCreated(bubble.id)) setInviteOpen(true);
  }, [bubble.id]);
  const alone = data?.memberIds?.length === 1;

  const memberIds = new Set(data?.memberIds ?? []);
  // Requests I already voted on drop out (Settings lists them all).
  const awaiting = (data?.requests ?? []).filter((r) => !r.approver_ids.includes(userId));

  async function vote(r: JoinRequest, approve: boolean) {
    setError(null);
    const { error } = approve
      ? await supabase.rpc("approve_join_request", { p_request_id: r.id })
      : await supabase.rpc("reject_join_request", { p_request_id: r.id });
    if (error) setError(errorText(error));
    void load();
  }

  const feed: FeedItem[] | null = data && [
    ...data.chat.map((m) => ({
      key: `chat-${m.id}`,
      at: m.created_at,
      href: "/chat",
      kind: "chat" as const,
      icon: <MessagesSquare size={22} strokeWidth={2.4} />,
      author: m.sender,
      badge: unread,
      body: <p className="line-clamp-3 font-display text-[17px] font-bold wrap-anywhere">{m.kind === "poll" ? `${POLL_PREFIX}${m.content}` : m.content || (m.image_path ? `📷 ${t("chat.photo")}` : "")}</p>,
    })),
    ...data.food.filter((f) => foodVisible(f, fmt.now.getTime())).map((f) => ({
      key: `food-${f.id}`,
      at: f.created_at,
      href: "/food",
      kind: "food" as const,
      icon: <UtensilsCrossed size={22} strokeWidth={2.4} />,
      author: f.user,
      body: (
        <div className="flex gap-3">
          <Img src={f.image} alt={f.description || t("food.imageAlt")} className="h-[60px] w-[60px] shrink-0 rounded-small object-cover" />
          <p className="text-[15px]">{f.description || t("food.sharedSomeFood")}</p>
        </div>
      ),
    })),
    ...data.market.map((i) => ({
      key: `market-${i.id}`,
      at: i.created_at,
      href: "/marketplace",
      kind: "market" as const,
      icon: <Tag size={22} strokeWidth={2.4} />,
      author: i.owner,
      body: (
        <div className="flex items-center gap-3">
          <Img src={i.image} alt={i.title} className="h-[60px] w-[60px] shrink-0 rounded-small object-cover" />
          <div className="space-y-1.5">
            <p className="font-display font-bold">{i.title}</p>
            <StatusBadge status={i.status} />
          </div>
        </div>
      ),
    })),
    ...data.events.map((e) => ({
      key: `event-${e.id}`,
      at: e.created_at,
      href: "/events",
      kind: "event" as const,
      icon: <CalendarDays size={22} strokeWidth={2.4} />,
      author: e.creator,
      body: (
        <div>
          <p className="font-display font-bold">{e.title}</p>
          <p className="text-sm text-muted">
            {fmt.dateTime(e.datetime)}
            {e.location ? ` · ${e.location}` : ""} · {t("events.goingCount", { count: e.rsvp_list.length })}
          </p>
        </div>
      ),
    })),
    ...data.links.map((l) => ({
      key: `link-${l.id}`,
      at: l.created_at,
      href: "/links",
      kind: "link" as const,
      icon: <Link2 size={22} strokeWidth={2.4} />,
      author: l.user,
      body: (
        <div>
          <p className="font-display font-bold">{l.title || l.url}</p>
          <p className="truncate text-sm text-muted">
            {l.tags.map((tg) => `#${tg}`).join(" ")} {l.url}
          </p>
        </div>
      ),
    })),
  ].sort((a, b) => b.at.localeCompare(a.at));

  const hue = hueFor(bubble.id);
  const firstName = profile?.name?.split(" ")[0];
  return (
    <div>
      <PushCard />
      {/* Hero card in the bubble's colour (6.3) */}
      <section
        className={`${hueClass(hue)} anim-pop-soft relative mb-7 overflow-hidden rounded-hero p-5 shadow-glow sm:p-6`}
        style={{ background: "linear-gradient(135deg, var(--h-from), var(--h-to))", color: "var(--h-on)" }}
        data-testid="home-hero"
      >
        <span aria-hidden className="absolute -right-12 -top-16 h-48 w-48 rounded-full bg-white/[0.16]" />
        <span aria-hidden className="absolute -bottom-10 right-16 h-28 w-28 rounded-full bg-white/[0.14]" />
        <span aria-hidden className="absolute right-6 top-6 h-8 w-8 rounded-full border-2 border-white/30" />
        <div className="relative">
          {firstName && <p className="text-[15px] font-semibold opacity-90">{t("home.greeting", { name: firstName })}</p>}
          <h2 className="mt-0.5 text-[28px] font-black leading-tight">{bubble.name}</h2>
          {bubble.description && <p className="mt-1 line-clamp-3 max-w-xl text-[15px] opacity-90">{bubble.description}</p>}
          <div className="mt-4 flex flex-wrap gap-2">
            <Link href="/links" className="press inline-flex h-9 items-center gap-1.5 rounded-full px-4 font-display text-[15px] font-bold" style={HERO_PILL}>
              <Link2 size={16} strokeWidth={2.6} /> {t("nav.links")}
            </Link>
            {/* Alone in the bubble: the Invite button stands out (solid) until someone joins. */}
            <button
              type="button"
              onClick={() => setInviteOpen(true)}
              className="press inline-flex h-9 items-center gap-1.5 rounded-full px-4 font-display text-[15px] font-bold"
              style={alone ? HERO_PILL_SOLID : HERO_PILL}
              data-testid="home-invite"
              data-alone={alone || undefined}
            >
              <UserPlus size={16} strokeWidth={2.6} /> {t("home.invite")}
            </button>
          </div>
          {alone && (
            <p className="mt-2 text-[15px] font-semibold opacity-90" data-testid="home-alone-hint">
              {t("home.alone")}
            </p>
          )}
        </div>
      </section>
      <Modal open={inviteOpen} onClose={() => setInviteOpen(false)} title={t("home.inviteTitle")}>
        <div data-testid="invite-sheet">
          <p className="mb-4 text-muted">{t("home.inviteBody")}</p>
          <InviteTicket bubble={bubble} />
        </div>
      </Modal>
      {awaiting.length > 0 && (
        <section className="mb-7" data-testid="home-requests">
          <SectionTitle hue="mint" count={awaiting.length}>
            {t("home.waitingForApproval")}
          </SectionTitle>
          <ErrorText>{error}</ErrorText>
          <ul className="space-y-3">
            {awaiting.map((r) => (
              <JoinRequestCard
                key={r.id}
                request={r}
                userId={userId}
                memberIds={memberIds}
                maxSize={bubble.max_size}
                onApprove={() => void vote(r, true)}
                onReject={() => void vote(r, false)}
              />
            ))}
          </ul>
        </section>
      )}
      <h2 className="mb-3 text-[20px] font-extrabold">{t("home.whatsNew")}</h2>
      <StaleNotice show={sync.failed} onRetry={sync.retry} />
      {feed === null ? (
        sync.failed ? (
          <LoadError onRetry={sync.retry} />
        ) : (
          <PageLoader />
        )
      ) : feed.length === 0 ? (
        <EmptyState title={t("home.emptyTitle")} hint={t("home.emptyHint")} hue={hue} />
      ) : (
        <ul className="grid grid-cols-1 gap-3 md:grid-cols-2">
          {feed.map((item, i) => (
            <li key={item.key} className={`anim-rise min-w-0 ${hueClass(KIND_HUE[item.kind])}`} style={{ "--i": i } as CSSProperties}>
              <Link href={item.href} className="card press flex h-full gap-3 p-4 hover:shadow-float" data-testid="feed-card">
                <FeatureBadge hue={KIND_HUE[item.kind]}>{item.icon}</FeatureBadge>
                <div className="min-w-0 flex-1">
                  {/* Sticker kind label (8.5): the feature gradient, a die-cut edge and a fixed tilt per kind. */}
                  <div className="mb-1.5 flex items-center gap-2">
                    <span className="sticker" data-testid="feed-sticker" style={{ "--tilt": `${STICKER_TILT[item.kind]}deg` } as CSSProperties}>
                      {t(`home.${item.kind}`)}
                    </span>
                    {item.badge ? (
                      <>
                        <UnreadBadge count={item.badge} className="ml-auto" />
                        <span className="sr-only">{t("chat.unread", { count: item.badge })}</span>
                      </>
                    ) : null}
                    <span className={`${item.badge ? "" : "ml-auto "}shrink-0 text-xs text-muted`}>{fmt.relative(item.at)}</span>
                  </div>
                  {item.body}
                  {item.author && (
                    <div className="mt-2 flex items-center gap-2 text-sm text-muted">
                      <Avatar name={item.author.name} id={item.author.id} src={item.author.avatar} size={22} decorative />
                      {item.author.name}
                    </div>
                  )}
                </div>
              </Link>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

/** The hero's pills (Links, Invite): a frosted pill in the bubble's colour. */
const HERO_PILL: CSSProperties = {
  background: "color-mix(in srgb, var(--h-on) 16%, transparent)",
  boxShadow: "inset 0 0 0 1px color-mix(in srgb, var(--h-on) 25%, transparent)",
};

/** Invite while alone in the bubble: solid, the hero's text colour as fill. */
const HERO_PILL_SOLID: CSSProperties = {
  background: "var(--h-on)",
  color: "var(--h-from)",
  boxShadow: "0 6px 18px -8px color-mix(in srgb, var(--h-to) 80%, black)",
};
