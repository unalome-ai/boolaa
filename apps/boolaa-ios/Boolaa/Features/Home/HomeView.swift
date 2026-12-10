import SwiftUI

/// One entry of the combined Home feed.
enum FeedItem: Identifiable, Hashable, Sendable {
    case message(ChatMessage)
    case food(FoodPost)
    case market(MarketItem)
    case event(BubbleEvent)
    case link(SharedLink)

    var id: String {
        switch self {
        case .message(let m): "m-\(m.id)"
        case .food(let f): "f-\(f.id)"
        case .market(let i): "i-\(i.id)"
        case .event(let e): "e-\(e.id)"
        case .link(let l): "l-\(l.id)"
        }
    }

    /// What Report/Block act on for this card.
    var reportTarget: ReportTarget {
        switch self {
        case .message(let m): .message(m)
        case .food(let f): .food(f)
        case .market(let i): .market(i)
        case .event(let e): .event(e)
        case .link(let l): .link(l)
        }
    }

    /// Recency key: when the item was posted.
    var date: Date {
        switch self {
        case .message(let m): m.createdAt
        case .food(let f): f.createdAt
        case .market(let i): i.createdAt
        case .event(let e): e.createdAt
        case .link(let l): l.createdAt
        }
    }

    /// Merges the sections into one feed, newest first. Chat is a single card: the newest message,
    /// with the unread count on it (FeedCard), not one card per message.
    static func combine(messages: [ChatMessage], food: [FoodPost], market: [MarketItem],
                        events: [BubbleEvent], links: [SharedLink]) -> [FeedItem] {
        let chat = messages.max { $0.createdAt < $1.createdAt }.map { [FeedItem.message($0)] } ?? []
        // Home never shows expired or handed-over food (docs/boolaa-spec.md, "Food expiry").
        return (chat + food.filter { $0.isVisible(at: .now) }.map(FeedItem.food) + market.map(FeedItem.market)
         + events.map(FeedItem.event) + links.map(FeedItem.link))
            .sorted { $0.date > $1.date }
    }
}

@MainActor
@Observable
final class HomeModel: CacheFirstModel {
    var items: [FeedItem] = []
    /// Pending requests to join the current bubble, and the members whose votes count.
    var requests: [JoinRequest] = []
    var memberIDs: Set<UUID> = []
    var loaded = false
    var failed = false
    var error: String?

    /// What the offline cache keeps for Home (`home.<bubble id>`).
    struct Snapshot: Codable, Sendable {
        var messages: [ChatMessage]
        var food: [FoodPost]
        var market: [MarketItem]
        var events: [BubbleEvent]
        var links: [SharedLink]
        // Optional so a cache written before they existed still decodes.
        var requests: [JoinRequest]? = nil
        var memberIDs: [UUID]? = nil
    }
    @ObservationIgnored private let reloads = ReloadCoalescer()

    /// The bubble has exactly one approved member (me): Home pushes the Invite pill.
    var isAlone: Bool { loaded && memberIDs.count == 1 }

    /// Requests waiting for my vote (approved or rejected ones by me drop out; Settings lists them all).
    func requestsAwaitingVote(by me: UUID?) -> [JoinRequest] {
        requests.filter { r in !(me.map(r.approverIds.contains) ?? false) }
    }

    /// Keeps the join requests (and the member count their progress needs) live while Home is shown.
    func listen(api: BoolaaAPI, bubbleID: UUID) async {
        await LiveChanges.observe(
            api.client,
            topic: "home:\(bubbleID.uuidString.lowercased())",
            watches: [
                .init(table: "bubble_members", column: "bubble_id", equals: bubbleID,
                      deleteMatches: { LiveChanges.record($0, "bubble_id", is: bubbleID) }),
                .init(table: "join_requests", column: "bubble_id", equals: bubbleID,
                      deleteMatches: { [weak self] old in
                          guard let id = LiveChanges.id(of: old) else { return false }
                          return await self?.requests.contains { $0.id == id } ?? false
                      }),
            ],
            onChange: { [weak self] in
                self?.reloads.schedule { [weak self] in await self?.load(api: api, bubbleID: bubbleID) }
            }
        )
    }

    /// The cached feed first (offline / slow network), then the server's.
    func load(api: BoolaaAPI, bubbleID: UUID) async {
        await loadCacheFirst(
            key: OfflineCache.Key.home(bubbleID),
            apply: { (s: Snapshot) in
                // Cached upcoming events may have started meanwhile; the feed only lists upcoming ones.
                items = FeedItem.combine(messages: s.messages, food: s.food, market: s.market,
                                         events: s.events.filter { $0.datetime >= .now }, links: s.links)
                requests = s.requests ?? []
                memberIDs = Set(s.memberIDs ?? [])
            },
            fetch: {
                async let m = api.chatMessages(bubbleID: bubbleID, limit: 1, includeDeleted: false)
                async let f = api.foodPosts(bubbleID: bubbleID, limit: 5)
                async let i = api.marketItems(bubbleID: bubbleID, limit: 5)
                async let e = api.upcomingEvents(bubbleID: bubbleID, limit: 5)
                async let l = api.links(bubbleID: bubbleID, limit: 5)
                async let r = api.joinRequests(bubbleID: bubbleID)
                async let mem = api.members(bubbleID: bubbleID)
                return try await Snapshot(messages: m, food: f, market: i, events: e, links: l,
                                          requests: r, memberIDs: mem.map(\.userId))
            })
        WidgetSync.shared.scheduleRefresh()
    }
}

struct HomeView: View {
    @Environment(SessionStore.self) private var session
    @Environment(Connectivity.self) private var connectivity
    @Environment(ShellRouter.self) private var router
    @Environment(UnreadStore.self) private var unread
    @State private var model = HomeModel()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let bubble = session.currentBubble {
                    BubbleHero(bubble: bubble, firstName: session.profile?.displayName.split(separator: " ").first.map(String.init),
                               alone: model.isAlone) {
                        router.open(.links)
                    } onInvite: {
                        router.showInvite = true
                    }
                    .popIn(0)
                }
                let awaiting = model.requestsAwaitingVote(by: session.userID)
                if !awaiting.isEmpty {
                    SectionHeader(title: LocalizedStringResource("Waiting for your approval", comment: "Home section title: join requests the user hasn't approved or rejected yet"),
                                  count: awaiting.count, hue: .mint)
                        .accessibilityIdentifier("home-requests")
                    ForEach(awaiting) { request in
                        JoinRequestRow(request: request, memberIDs: model.memberIDs,
                                       maxSize: session.currentBubble?.maxSize ?? .max, myID: session.userID) {
                            await vote { _ = try await session.api.approveJoinRequest(id: request.id) }
                        } onReject: {
                            await vote { try await session.api.rejectJoinRequest(id: request.id) }
                        }
                        .motionTransition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                // After the first bubble: explain, then (on tap) the iOS prompt. Never at launch.
                PushPermissionCard(showsDismiss: true).transition(.opacity)

                LoadIssueView(failed: model.failed, hasContent: model.loaded) { await reload() }
                if model.loaded && model.items.isEmpty {
                    EmptyStateView(title: LocalizedStringResource("Nothing new yet", comment: "Home feed empty state title"),
                                   message: LocalizedStringResource("Be the first: say hi, plan something or share a snack.", comment: "Home feed empty state hint"),
                                   hue: MascotPlace.home.hue(bubble: Hue.forID(session.currentBubble?.id)))
                }
                if !model.items.isEmpty {
                    SectionHeader(title: "What's new")
                }
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                    Button { open(item) } label: { FeedCard(item: item, unread: unread.count(for: session.currentBubble?.id)) }
                        .buttonStyle(.squish)
                        .safetyContextMenu(item.reportTarget)
                        .scrollFade()
                        .popIn(index + 1)
                }
                if !model.loaded && !model.failed { Delayed { SkeletonList().padding(.top, 8) } }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, Theme.tabBarClearance)
        }
        .refreshFeedback { await reload() }
        // Also after reconnecting or coming back to the foreground (Connectivity.refreshGeneration).
        .task(id: connectivity.refreshGeneration) { await reload() }
        .autoRetry(failed: model.failed) { await reload() }
        .errorAlert($model.error)
        .task(id: session.currentBubble?.id) {
            guard let id = session.currentBubble?.id else { return }
            await model.listen(api: session.api, bubbleID: id)
        }
        // A new message (the unread count moves): refresh the chat card's preview.
        .onChange(of: unread.count(for: session.currentBubble?.id)) { Task { await reload() } }
        // Admitted to a bubble: Home cheers once, in that bubble's colour (§8.4).
        .task(id: session.currentBubble?.id) {
            guard let bubble = session.currentBubble, session.takeWelcome(for: bubble.id) else { return }
            try? await Task.sleep(for: .milliseconds(300))
            CheerCenter.shared.show(CheerCenter.joined(bubble.name), hue: Hue.forID(bubble.id))
        }
    }

    private func reload() async {
        guard let id = session.currentBubble?.id else { return }
        await model.load(api: session.api, bubbleID: id)
    }

    /// Approve / reject from Home, then reload (the row drops out once I've voted).
    private func vote(_ action: () async throws -> Void) async {
        do {
            try await action()
            await reload()
        } catch { model.error = error.userMessage }
    }

    private func open(_ item: FeedItem) {
        withAnimation(Motion.snappy) {
            switch item {
            case .message: router.open(.chat)
            case .food: router.tab = .food
            case .market: router.tab = .marketplace
            case .event: router.tab = .events
            case .link: router.open(.links)
            }
        }
    }
}

/// The current bubble as a big, glossy card in its own colour.
struct BubbleHero: View {
    var bubble: Bubble
    var firstName: String?
    /// Only the user is in the bubble: the Invite pill is filled and a hint sits under the pills.
    var alone = false
    var onLinks: () -> Void
    var onInvite: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let hue = Hue.forID(bubble.id)
        VStack(alignment: .leading, spacing: 6) {
            if let firstName {
                Text("Hi, \(firstName)!", comment: "Greeting on the Home card; the argument is the user's first name")
                    .font(.rounded(.subheadline, weight: .semibold))
            }
            Text(verbatim: bubble.name)
                .font(.rounded(.title, weight: .heavy))
                .lineLimit(2).minimumScaleFactor(0.75)
            if let d = bubble.description?.nilIfEmpty {
                Text(verbatim: d).font(.subheadline.weight(.medium)).lineLimit(6)
            }
            let pills = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            pills {
                Button(action: onLinks) {
                    pill(Label("Links", systemImage: "link"), hue: hue, prominent: false)
                }
                .buttonStyle(.squish)
                .accessibilityIdentifier("home-links")
                Button(action: onInvite) {
                    pill(Label { Text("Invite", comment: "Home card pill that opens the invite sheet") } icon: { Image(systemName: "person.badge.plus") },
                         hue: hue, prominent: alone)
                }
                .buttonStyle(.squish)
                .accessibilityIdentifier("home-invite")
            }
            .padding(.top, 8)
            if alone {
                Text("It's just you here. Invite your friends!", comment: "Home card hint when the user is the only member of the bubble")
                    .font(.rounded(.footnote, weight: .semibold))
                    .padding(.top, 2)
                    .accessibilityIdentifier("home-alone-hint")
            }
        }
        .foregroundStyle(hue.onFill)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: hue.onFill == .white ? [hue.fill, hue.deep] : [hue.glow, hue.fill],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Decorative bubbles, shapes only.
                Circle().fill(.white.opacity(0.16)).frame(width: 150, height: 150).offset(x: 46, y: -58)
                Circle().fill(.white.opacity(0.14)).frame(width: 64, height: 64).offset(x: -96, y: 62)
                    .floating(amplitude: 4, period: 6)
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1.5).frame(width: 30, height: 30).offset(x: -40, y: 22)
                    .floating(amplitude: 6, period: 4.5, phase: 0.4)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
            .shadow(color: hue.fill.opacity(0.35), radius: 16, y: 10)
        }
    }

    /// A pill on the hero: translucent, or solid in the card's text colour (high contrast) when `prominent`.
    private func pill(_ label: some View, hue: Hue, prominent: Bool) -> some View {
        label
            .font(.rounded(.subheadline, weight: prominent ? .heavy : .regular))
            .foregroundStyle(prominent ? (hue.onFill == .white ? hue.deep : hue.glow) : hue.onFill)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(prominent ? hue.onFill : hue.onFill.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(hue.onFill.opacity(prominent ? 0 : 0.25), lineWidth: 1))
    }
}

struct FeedCard: View {
    var item: FeedItem
    /// Unread chat messages in the bubble, shown on the chat card only.
    var unread = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let large = typeSize.isAccessibilitySize
        // At the accessibility sizes the badge, text and thumbnail stack so the text keeps the full width.
        AdaptiveStack(spacing: 12, horizontalAlignment: .top) {
            FeatureBadge(icon: feature.icon, hue: feature.hue)

            VStack(alignment: .leading, spacing: 3) {
                AdaptiveStack(spacing: 4) {
                    // §8.5 sticker: the kind on the feature gradient, tilted (upright at the accessibility sizes).
                    StickerLabel(text: kind, kind: sticker)
                    if !large { Spacer() }
                    if case .message = item { UnreadBadge(count: unread) }
                    Text(item.date.relativeShort).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(large ? 2 : 1)
                }
                Text(verbatim: title).font(.rounded(.body, weight: .bold)).lineLimit(large ? 5 : 2).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                if let subtitle { Text(verbatim: subtitle).font(.subheadline).foregroundStyle(Theme.inkSecondary).lineLimit(large ? 4 : 2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let image {
                RemoteImage(url: image, hue: feature.hue)
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed-\(item.id)")
    }

    private var feature: Feature {
        switch item {
        case .message: .chat
        case .food: .food
        case .market: .market
        case .event: .events
        case .link: .links
        }
    }

    private var sticker: StickerKind {
        switch item {
        case .message: .chat
        case .food: .food
        case .market: .market
        case .event: .event
        case .link: .link
        }
    }

    private var kind: LocalizedStringResource {
        switch item {
        case .message: LocalizedStringResource("Chat", comment: "Home feed card kind")
        case .food: LocalizedStringResource("Food Circle", comment: "Home feed card kind")
        case .market: LocalizedStringResource("Marketplace", comment: "Home feed card kind")
        case .event: LocalizedStringResource("Event", comment: "Home feed card kind (sticker label)")
        case .link: LocalizedStringResource("Link", comment: "Home feed card kind")
        }
    }

    private var title: String {
        switch item {
        case .message(let m): Self.messageTitle(m)
        case .food(let f): f.description?.nilIfEmpty ?? String(localized: "New food post")
        case .market(let i): i.title
        case .event(let e): e.title
        case .link(let l): l.title?.nilIfEmpty ?? l.url
        }
    }

    /// A photo without a caption shows the "Photo" label; a poll shows its question with 📊 in front.
    static func messageTitle(_ m: ChatMessage) -> String {
        m.previewText.nilIfEmpty ?? (m.imagePath != nil ? String(localized: "Photo", comment: "Home card / chat preview for a photo message without a caption") : "")
    }

    private var subtitle: String? {
        switch item {
        case .message(let m): m.sender?.displayName
        case .food(let f): f.user.map { String(localized: "by \($0.displayName)", comment: "Author line; the argument is a name") }
        case .market(let i): [String(localized: i.status.label), i.owner?.displayName].compactMap { $0 }.joined(separator: " · ")
        case .event(let e): [e.datetime.formatted(date: .abbreviated, time: .shortened), e.location].compactMap { $0 }.joined(separator: " · ")
        case .link(let l): l.tags.isEmpty ? URL(string: l.url)?.host() : l.tags.map { "#\($0)" }.joined(separator: " ")
        }
    }

    private var image: String? {
        switch item {
        case .food(let f): f.image
        case .market(let i): i.image
        default: nil
        }
    }
}
