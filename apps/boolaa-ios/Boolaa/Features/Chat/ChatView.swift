import Supabase
import SwiftUI

@MainActor
@Observable
final class ChatModel {
    private(set) var messages: [ChatMessage] = []
    private(set) var loaded = false
    private(set) var loadingOlder = false
    /// The oldest page was shorter than a full page: nothing older to load.
    private(set) var reachedStart = false
    /// "New messages" divider: above this message until the chat closes.
    private(set) var dividerID: UUID?
    var error: String?
    /// A message opened from search: the view scrolls to it once, then rings it for a few seconds.
    var jumpTarget: UUID?
    var highlighted: UUID?
    let images = ChatImageURLs()
    let reactions = ReactionStore(.chatMessage)
    /// Polls of the loaded poll messages, with their votes (docs/boolaa-spec.md, "Polls").
    let polls = PollStore()
    private var authors: [UUID: UserProfile] = [:]
    private var api: BoolaaAPI?
    private var bubbleID: UUID?
    /// `mention_candidates`: the composer's list and who renders as a mention (docs/boolaa-spec.md, "Mentions").
    private(set) var candidates: [MentionCandidate] = []
    var candidateNames: [UUID: String] { Dictionary(candidates.map { ($0.userID, $0.displayName) }, uniquingKeysWith: { a, _ in a }) }
    private var candidatesLoadedAt: Date?

    /// Loads the candidates (chat open, bubble switch, reconnect / foreground, block / unblock).
    func loadCandidates() async {
        guard let api, let bubbleID else { return }
        candidatesLoadedAt = .now
        guard let rows = try? await api.mentionCandidates(bubbleID: bubbleID), self.bubbleID == bubbleID else { return }
        candidates = rows
        OfflineCache.shared.save(rows, key: OfflineCache.Key.mentionCandidates(bubbleID))
    }

    /// A message mentions someone who is neither the reader nor a candidate (they may have just joined):
    /// reload the candidates, at most once every 30 s.
    private func noteMentions(of message: ChatMessage) {
        let unknown = Mentions.unknownUsers(message.mentions ?? [], me: me, known: Set(candidates.map(\.userID)))
        guard !unknown.isEmpty else { return }
        if let at = candidatesLoadedAt, Date.now.timeIntervalSince(at) < 30 { return }
        Task { await loadCandidates() }
    }

    /// A member's name and avatar, from the members loaded for the chat (voters in the Votes sheet).
    func author(_ id: UUID) -> UserProfile? { authors[id] }

    private func withAuthor(_ message: ChatMessage) -> ChatMessage {
        var message = message
        if message.sender == nil { message.sender = authors[message.senderId] }
        if let sender = message.sender { authors[sender.id] = sender }
        return message
    }

    /// The signed-in user, so live messages from others can be announced to VoiceOver.
    private var me: UUID?

    /// A realtime INSERT: merged, and announced politely when it is someone else's new message.
    func mergeLive(_ message: ChatMessage) {
        let isNew = !messages.contains { $0.id == message.id }
        merge(message)
        noteMentions(of: message)
        // A poll message that arrives live loads its poll the same way as a page.
        if message.isPoll, !message.isDeleted, polls.poll(forMessage: message.id) == nil {
            Task { await loadPolls(of: [message]) }
        }
        if isNew, message.senderId != me, !message.isDeleted {
            let name = messages.first { $0.id == message.id }?.sender?.displayName ?? String(localized: "Someone")
            A11y.announce(A11y.join([A11y.newMessageFrom(name), message.content]))
        }
    }

    /// INSERT (realtime or our own insert, which may both deliver it): add or replace by id.
    func merge(_ message: ChatMessage) {
        messages = ChatTimeline.upsert(messages, withAuthor(message))
        signPhotos(of: [message])
        scheduleCacheSave()
    }

    /// UPDATE (a deletion): replace in place.
    func update(_ message: ChatMessage) {
        messages = ChatTimeline.applyUpdate(messages, withAuthor(message))
        if message.isDeleted {
            reactions.dropTarget(message.id)
            polls.dropMessage(message.id)
        }
        scheduleCacheSave()
    }

    private func loadReactions(of rows: [ChatMessage]) async {
        guard let api, let bubbleID else { return }
        await reactions.load(api: api, bubbleID: bubbleID, targetIDs: rows.filter { !$0.isDeleted }.map(\.id))
    }

    private func loadPolls(of rows: [ChatMessage]) async {
        guard let api else { return }
        await polls.load(api: api, messages: rows)
    }

    func vote(_ poll: Poll, option: UUID, me: UUID?) async {
        guard let api else { return }
        if let e = await polls.vote(api: api, poll: poll, option: option, me: me) { error = e }
    }

    func close(_ poll: Poll) async {
        guard let api else { return }
        if let e = await polls.close(api: api, poll: poll) { error = e }
    }

    /// Posts a poll; the message arrives through the chat channel like any other. Returns the error, if any.
    func createPoll(question: String, options: [String], multiple: Bool) async -> String? {
        guard let api, let bubbleID else { return String(localized: UserFacingError.generic.message) }
        do {
            let created = try await api.createPoll(bubbleID: bubbleID, question: question, options: options, multiple: multiple)
            // Don't wait for the live INSERT: show the message (and its poll) at once.
            if let row = try? await api.chatMessage(id: created.messageId), self.bubbleID == bubbleID {
                merge(row)
                await loadPolls(of: [row])
            }
            return nil
        } catch {
            return error.userMessage
        }
    }

    func react(_ message: ChatMessage, _ kind: ReactionKind, me: UUID?) async {
        guard let api, !message.isDeleted else { return }
        if let e = await reactions.toggle(api: api, target: message.id, kind: kind, me: me) { error = e }
    }

    private func signPhotos(of messages: [ChatMessage]) {
        let paths = ChatTimeline.imagePaths(messages)
        guard !paths.isEmpty, let api else { return }
        Task { await images.sign(paths, api: api) }
    }

    /// The last load failed (inline error, or the stale notice over the cached page).
    private(set) var failed = false
    private var cacheSave: Task<Void, Never>?
    var currentBubbleID: UUID? { bubbleID }

    /// The newest page; `lastReadAt` is the marker from before the chat was marked read (divider).
    /// The cached newest page shows first (offline / slow network).
    func load(api: BoolaaAPI, bubbleID: UUID, me: UUID?, lastReadAt: @MainActor () async -> Date?) async {
        self.api = api
        self.bubbleID = bubbleID
        self.me = me
        if !loaded, let cached = OfflineCache.shared.read([ChatMessage].self, key: OfflineCache.Key.chat(bubbleID)) {
            messages = cached.map(withAuthor)
            reachedStart = ChatTimeline.reachedStart(pageCount: cached.count)
            loaded = true
        }
        if candidates.isEmpty, let cached = OfflineCache.shared.read([MentionCandidate].self, key: OfflineCache.Key.mentionCandidates(bubbleID)) {
            candidates = cached
        }
        do {
            async let page = api.chatPage(bubbleID: bubbleID, beforeID: nil)
            async let members = api.members(bubbleID: bubbleID)
            async let mentionable: Void = loadCandidates()
            let marker = await lastReadAt()
            for m in (try? await members) ?? [] { if let u = m.user { authors[u.id] = u } }
            let rows = (try await page).map(withAuthor)
            messages = rows
            reachedStart = ChatTimeline.reachedStart(pageCount: rows.count)
            dividerID = ChatTimeline.dividerID(rows, lastReadAt: marker, me: me)
            loaded = true
            failed = false
            Connectivity.shared.reportSuccess()
            OfflineCache.shared.save(rows, key: OfflineCache.Key.chat(bubbleID))
            signPhotos(of: rows)
            await mentionable
            async let pollsLoaded: Void = loadPolls(of: rows)
            await loadReactions(of: rows)
            await pollsLoaded
        } catch {
            noteFailure(error)
        }
    }

    /// Back online / in the foreground / Try again: fetch the newest page and merge it, keeping the scroll
    /// position. If more than a page was missed (no overlap), the newest page replaces the list.
    func refresh() async {
        guard let api, let bubbleID else { return }
        guard loaded else {
            await load(api: api, bubbleID: bubbleID, me: me) { nil }
            return
        }
        do {
            async let mentionable: Void = loadCandidates()
            let rows = try await api.chatPage(bubbleID: bubbleID, beforeID: nil).map(withAuthor)
            await mentionable
            let held = Set(messages.map(\.id))
            if rows.count >= BoolaaAPI.chatPageSize, !rows.contains(where: { held.contains($0.id) }) {
                messages = rows
                reachedStart = false
            } else {
                for row in rows { messages = ChatTimeline.upsert(messages, row) }
            }
            failed = false
            Connectivity.shared.reportSuccess()
            scheduleCacheSave()
            signPhotos(of: rows)
            await loadReactions(of: rows)
            await loadPolls(of: messages) // reconnect / foreground: the polls of every loaded message
        } catch {
            noteFailure(error)
        }
    }

    private func noteFailure(_ error: any Error) {
        guard !Task.isCancelled else { return }
        failed = true
        Connectivity.shared.report(error)
        _ = UserFacingError.classify(error) // "session not verified" / "account suspended" re-run the gate
    }

    /// Keeps the cached newest page current as messages arrive (debounced).
    private func scheduleCacheSave() {
        guard let bubbleID else { return }
        cacheSave?.cancel()
        cacheSave = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            OfflineCache.shared.save(Array(messages.suffix(BoolaaAPI.chatPageSize)), key: OfflineCache.Key.chat(bubbleID))
        }
    }

    /// Loads the page before the oldest message. `onPrepended` runs in the same update as the
    /// prepend, with the previously-first message, so the view can keep it where it was.
    func loadOlder(onPrepended: (UUID) -> Void) async {
        guard loaded, !loadingOlder, !reachedStart, let api, let bubbleID, let anchor = messages.first?.id else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await api.chatPage(bubbleID: bubbleID, beforeID: anchor).map(withAuthor)
            reachedStart = ChatTimeline.reachedStart(pageCount: page.count)
            messages = ChatTimeline.prepend(messages, olderPage: page)
            onPrepended(anchor)
            signPhotos(of: page)
            await loadReactions(of: page)
            await loadPolls(of: page)
        } catch {
            // Offline: no alert per scroll; the banner explains and scrolling up again retries.
            if Connectivity.isNetworkError(error) { Connectivity.shared.report(error) } else { self.error = error.userMessage }
        }
    }

    /// Loads the window from `id` to the newest message (`chat_messages_around`, contiguous with what is
    /// loaded, so live messages and older pages keep working) and asks the view to scroll to it.
    func jump(to id: UUID) async {
        guard let api, let bubbleID else { return }
        do {
            let rows = try await api.chatAround(bubbleID: bubbleID, messageID: id).map(withAuthor)
            let window = ChatJump.window(rows, target: id)
            guard window.found else {
                error = String(localized: "We couldn't find that message in the chat.")
                return
            }
            if window.reachedStart { reachedStart = true }
            messages = ChatJump.merge(messages, window: rows)
            signPhotos(of: rows)
            jumpTarget = id
            await loadReactions(of: rows)
            await loadPolls(of: rows)
        } catch {
            self.error = error.userMessage
        }
    }

    /// Streams realtime INSERTs and UPDATEs for this bubble until the task is cancelled.
    func listen(client: SupabaseClient, bubbleID: UUID) async {
        let channel = client.realtimeV2.channel("chat:\(bubbleID.uuidString.lowercased())")
        let filter = RealtimePostgresFilter.eq("bubble_id", value: bubbleID)
        let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "chat_messages", filter: filter)
        let updates = channel.postgresChange(UpdateAction.self, schema: "public", table: "chat_messages", filter: filter)
        let reactionStreams = reactions.streams(on: channel, bubbleID: bubbleID,
                                                holds: { [weak self] id in self?.messages.contains { $0.id == id } ?? false })
        let pollStreams = polls.streams(on: channel, bubbleID: bubbleID)
        do {
            try await channel.subscribeWithError()
            await catchUp()
        } catch {
            // A cancelled subscription (the view went away or reloaded) is not an error, and offline the
            // banner already explains it (the chat resubscribes on reconnect).
            if !Task.isCancelled, Connectivity.shared.status == .online {
                self.error = String(localized: "Live updates are unavailable right now. Reopen the chat to see new messages.")
            }
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await reactionStreams() }
            group.addTask { await pollStreams() }
            group.addTask { [weak self] in
                for await action in inserts {
                    if let message = try? action.decodeRecord(as: ChatMessage.self, decoder: BoolaaJSON.decoder) {
                        await self?.mergeLive(message)
                    }
                }
            }
            group.addTask { [weak self] in
                for await action in updates {
                    if let message = try? action.decodeRecord(as: ChatMessage.self, decoder: BoolaaJSON.decoder) {
                        await self?.update(message)
                    }
                }
            }
        }
        await client.realtimeV2.removeChannel(channel)
    }

    /// Whatever arrived or changed between the first page and the subscription.
    private func catchUp() async {
        guard let api, let bubbleID, let rows = try? await api.chatPage(bubbleID: bubbleID, beforeID: nil) else { return }
        for row in rows { merge(row) }
        await loadReactions(of: rows)
        await loadPolls(of: messages)
    }

    /// Soft-deletes one of our own messages, shows the placeholder at once, then removes its photo (best effort).
    func delete(_ message: ChatMessage, api: BoolaaAPI, userID: UUID) async {
        do {
            let path = try await api.deleteChatMessage(id: message.id)
            update(message.asDeleted())
            await api.removeChatImage(path: path, userID: userID)
        } catch {
            self.error = error.userMessage
        }
    }
}

/// A chat photo opened full screen.
private struct ViewedPhoto: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Bubble chat (spec §6, "Chat"): pages of 50 loaded as you scroll up, realtime inserts and updates,
/// photos, deleting your own messages, unread marker and the "New messages" divider.
struct ChatView: View {
    /// The always-open chat pane of a wide screen: no Back button.
    var embedded = false
    @Environment(SessionStore.self) private var session
    @Environment(SafetyStore.self) private var safety
    @Environment(UnreadStore.self) private var unread
    @Environment(ShellRouter.self) private var router
    @Environment(Connectivity.self) private var connectivity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ChatModel()
    /// The load (bubble + block state) the model holds; a reconnect with the same key only refreshes.
    @State private var activeLoadKey: String?
    private var outbox: ChatOutbox { ChatOutbox.shared }
    /// Messages written here that the server hasn't confirmed ("Sending…" / "Not sent — tap to retry").
    private var pending: [PendingMessage] {
        guard let id = session.currentBubble?.id else { return [] }
        return outbox.pending(in: id, excluding: Set(model.messages.map(\.id)))
    }
    /// The composer's text with its @mention tokens.
    @State private var composerModel = MentionComposerModel()
    @State private var sending = false
    @State private var sentCount = 0
    @State private var pickerTaps = 0
    /// Messages present after the first load; only ones that arrive later pop in.
    @State private var initialIDs: Set<UUID>?
    @State private var visible = false
    @State private var lastMarked: UUID?
    @State private var pendingDelete: ChatMessage?
    // Polls: the "New poll" sheet, the "Votes" sheet and the "Close poll" confirmation.
    @State private var showPollSheet = false
    @State private var votesFor: Poll?
    @State private var pendingClose: Poll?
    @State private var viewing: ViewedPhoto?
    // Composer photo
    @State private var photo: Data?
    @State private var showPicker = false
    @State private var preparingPhoto = false
    /// The load (bubble + block state) whose first page has landed at the bottom: only then may
    /// scrolling near the top page in older messages.
    @State private var pagingArmedFor: String?

    private static let bottomID = "chat-bottom"

    /// One load of the chat: the current bubble plus the block/unblock version (RLS changes what is visible).
    private var loadKey: String { ChatScroll.loadKey(bubbleID: session.currentBubble?.id, contentVersion: safety.contentVersion) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ConnectivityBanner()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        pagingHeader
                        LoadIssueView(failed: model.failed, hasContent: model.loaded) { await model.refresh() }
                            .padding(.vertical, 8)
                        if !model.loaded && !model.failed {
                            Delayed { ProgressView().padding(.top, 40).accessibilityLabel(Text("Loading")) }
                        }
                        if model.loaded && model.messages.isEmpty && pending.isEmpty {
                            EmptyStateView(title: LocalizedStringResource("Say hi!", comment: "Chat empty state title"),
                                           message: LocalizedStringResource("Nobody's talked yet. Break the ice.", comment: "Chat empty state hint"),
                                           hue: MascotPlace.chat.hue(bubble: bubbleHue))
                                .padding(.top, 40)
                        }
                        ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                            let previous = index > 0 ? model.messages[index - 1] : nil
                            let next = index + 1 < model.messages.count ? model.messages[index + 1] : nil
                            let isMine = message.senderId == session.userID
                            let poll = message.isPoll && !message.isDeleted ? model.polls.poll(forMessage: message.id) : nil
                            VStack(spacing: 4) {
                                if message.id == model.dividerID { NewMessagesDivider() }
                                MessageRow(message: message,
                                           isMine: isMine,
                                           me: session.userID,
                                           meName: session.profile?.displayName,
                                           mentionNames: mentionNames,
                                           bubbleHue: bubbleHue,
                                           showAuthor: previous?.senderId != message.senderId || message.id == model.dividerID,
                                           endsGroup: next?.senderId != message.senderId,
                                           photoURL: model.images.url(for: message.imagePath),
                                           onPhotoTap: { url in viewing = ViewedPhoto(url: url) },
                                           reactions: message.isDeleted ? [] : model.reactions.summary(for: message.id, me: session.userID),
                                           poll: poll,
                                           pollTally: poll.flatMap { model.polls.tally($0, me: session.userID) },
                                           onVote: { option in if let poll { vote(poll, option) } },
                                           onShowVotes: { votesFor = poll })
                                    .reactionAccessibilityActions(enabled: !message.isDeleted) { react(message, $0) }
                                    .accessibilityActions {
                                        if !message.isDeleted {
                                            if let poll, canClose(poll) {
                                                Button { pendingClose = poll } label: { Text("Close poll") }
                                            }
                                            if isMine {
                                                Button { pendingDelete = message } label: { Text("Delete message") }
                                            } else {
                                                Button { safety.reportTarget = .message(message) } label: { Text(ReportTarget.message(message).type.reportTitle) }
                                            }
                                        }
                                    }
                                    .modifier(ChatMessageMenu(message: message, isMine: isMine,
                                                              onReact: { react(message, $0) },
                                                              onClosePoll: closePollAction(poll)) {
                                        pendingDelete = message
                                    })
                                    .modifier(MessagePop(enabled: initialIDs.map { !$0.contains(message.id) } ?? false,
                                                         anchor: isMine ? .bottomTrailing : .bottomLeading))
                                    .overlay {
                                        if model.highlighted == message.id {
                                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                                .strokeBorder(Theme.brandText, lineWidth: 3)
                                                .padding(-3)
                                                .allowsHitTesting(false)
                                                .transition(.opacity)
                                                .accessibilityIdentifier("chat-highlight")
                                        }
                                    }
                                if !message.isDeleted {
                                    let chips = model.reactions.summary(for: message.id, me: session.userID)
                                    if !chips.isEmpty {
                                        ReactionBar(summaries: chips, hue: .grape, addOnlyWithChips: true, filledMine: true) { react(message, $0) }
                                            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
                                            .padding(isMine ? .trailing : .leading, isMine ? 4 : 38)
                                    }
                                }
                            }
                        }
                        // Own identity space: a sent message keeps its client id, and the same id in both
                        // ForEach blocks of one LazyVStack left the stale "Sending…" row on screen.
                        ForEach(pending, id: \.pendingRowID) { message in
                            PendingMessageRow(message: message,
                                              mentionNames: mentionNames,
                                              hue: bubbleHue,
                                              onRetry: { Task { await outbox.retry(message.id) } },
                                              onDiscard: { discard(message) })
                                .transition(.opacity)
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                // §8.2 thread panel: card at 50 % over the background, radius 32, level-1 shadow, the bubble's
                // orbs behind the thread.
                .background {
                    ZStack {
                        Theme.card.opacity(Theme.Brand.chatPanel)
                        ChatOrbs(hue: bubbleHue)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                    .cardChrome(radius: Theme.Radius.hero)
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                // A new scroll view per load: after a bubble switch (e.g. a tapped push for another bubble
                // while the chat is open) it starts at the newest message like a fresh open, instead of
                // keeping the old offset, landing at the top and paging in older messages.
                .id(loadKey)
                // Near the top: load the previous page and keep the previously-first message in place.
                .onScrollGeometryChange(for: Bool.self) { geo in
                    geo.contentSize.height > geo.containerSize.height && geo.contentOffset.y + geo.contentInsets.top < 240
                } action: { _, nearTop in
                    guard ChatScroll.mayLoadOlder(nearTop: nearTop, initialLoaded: initialIDs != nil,
                                                  armedFor: pagingArmedFor, current: loadKey) else { return }
                    Task {
                        await model.loadOlder { anchor in proxy.scrollTo(anchor, anchor: .top) }
                    }
                }
                .onChange(of: model.messages.last?.id) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    Task { await markRead() }
                }
                .onChange(of: pending.map(\.id)) { old, new in
                    guard new.count > old.count else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
                // A message opened from search: centre it, ring it for 4 s.
                .onChange(of: model.jumpTarget) { _, target in
                    guard let target else { return }
                    model.jumpTarget = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(150))
                        withAnimation(Motion.resolve(Motion.gentle, reduceMotion: reduceMotion)) { proxy.scrollTo(target, anchor: .center) }
                        model.highlighted = target
                        try? await Task.sleep(for: .seconds(4))
                        if model.highlighted == target { withAnimation(Motion.gentle) { model.highlighted = nil } }
                    }
                }
                .onChange(of: composerModel.focused) { _, focused in
                    if focused { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
                }
            }
            composer
        }
        .background { ShellBackground() }
        .toolbar(.hidden, for: .navigationBar)
        // Reload (and resubscribe) after a block/unblock: RLS hides or shows the other person's messages.
        // Back online or in the foreground (Connectivity.refreshGeneration): the same load only fetches what
        // was missed and resubscribes, keeping the scroll position.
        .task(id: "\(loadKey)#\(connectivity.refreshGeneration)") {
            guard let id = session.currentBubble?.id else { return }
            let key = loadKey
            if activeLoadKey == key {
                await model.refresh()
                await markRead()
                await model.listen(client: session.api.client, bubbleID: id)
                return
            }
            if model.currentBubbleID != id { composerModel.forgetTokens() }
            activeLoadKey = key
            pagingArmedFor = nil
            initialIDs = nil
            lastMarked = nil
            model = ChatModel()
            let model = model
            outbox.onSent = { [weak model] row in
                if row.bubbleId == model?.currentBubbleID { model?.merge(row) }
            }
            let me = session.userID
            // The divider uses the marker from before this visit marks the chat read.
            await model.load(api: session.api, bubbleID: id, me: me) {
                await unread.refresh()
                return unread.lastReadAt[id]
            }
            composerModel.candidates = model.candidates
            initialIDs = Set(model.messages.map(\.id))
            if let target = router.takeChatJump() {
                await model.jump(to: target)
                initialIDs = Set(model.messages.map(\.id)) // the window doesn't pop in
            }
            // Let the first page settle at the bottom before scrolling up may page in older messages.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                if loadKey == key { pagingArmedFor = key }
            }
            await markRead()
            await model.listen(client: session.api.client, bubbleID: id)
        }
        .autoRetry(failed: model.failed) { await model.refresh() }
        .onChange(of: model.candidates) { _, candidates in composerModel.candidates = candidates }
        // The list appeared or its count changed: a polite announcement while VoiceOver runs.
        .onChange(of: MentionStrip.announcement(composerModel.list)) { _, text in
            if let text, UIAccessibility.isVoiceOverRunning { A11y.announce(text) }
        }
        // A mention push tapped while this bubble's chat is already open: jump to the message.
        .onChange(of: router.chatJump) { _, target in
            guard target != nil, initialIDs != nil, activeLoadKey == loadKey,
                  model.currentBubbleID == session.currentBubble?.id, let id = router.takeChatJump() else { return }
            Task { await model.jump(to: id) }
        }
        .onAppear {
            visible = true
            if let pending = router.takeChatDraft() {
                composerModel.append(pending.text, mention: pending.mention)
                composerModel.focused = true
            }
            Task { await markRead() }
        }
        .onDisappear { visible = false }
        // The embedded pane is already on screen when "Ask in chat" hands over a draft.
        .onChange(of: router.chatDraft) { _, draft in
            guard embedded, draft != nil, let pending = router.takeChatDraft() else { return }
            composerModel.append(pending.text, mention: pending.mention)
            composerModel.focused = true
        }
        // No banner for this chat's pushes while it's on screen; clear the ones already delivered.
        .reportsVisibleChat(session.currentBubble?.id)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await markRead() } }
        }
        .alert("Delete this message?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { message in
            Button("Delete", role: .destructive) {
                Interaction.destructiveConfirm.play()
                Task { await delete(message) }
            }
            .accessibilityIdentifier("chat-delete-confirm")
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It disappears for everyone in the bubble.")
        }
        .alert("Close this poll?", isPresented: Binding(get: { pendingClose != nil }, set: { if !$0 { pendingClose = nil } }),
               presenting: pendingClose) { poll in
            Button("Close poll", role: .destructive) {
                Interaction.destructiveConfirm.play()
                Task { await model.close(poll) }
            }
            .accessibilityIdentifier("poll-close-confirm")
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("No one can vote after that. The results stay.")
        }
        .sheet(isPresented: $showPollSheet) {
            PollComposerSheet(hue: bubbleHue) { question, options, multiple in
                await model.createPoll(question: question, options: options, multiple: multiple)
            }
        }
        .sheet(item: $votesFor) { poll in
            if let tally = model.polls.tally(poll, me: session.userID) {
                PollVotesSheet(poll: poll, tally: tally, me: session.userID, profile: { model.author($0) })
                    .presentationDetents([.medium, .large])
            }
        }
        .onAppear { if DebugHooks.initialOpen == "poll", !DebugHooks.pollSheetConsumed { DebugHooks.pollSheetConsumed = true; showPollSheet = true } }
        .fullScreenCover(item: $viewing) { photo in PhotoViewer(url: photo.url) }
        .photoSourcePicker(isPresented: $showPicker) { picked in Task { await preparePhoto(picked) } }
        .haptic(.send, trigger: sentCount)
        .haptic(.add, trigger: pickerTaps)
        .errorAlert($model.error)
    }

    /// Current names of the people a message may mention (the candidates), for rendering.
    private var mentionNames: [UUID: String] { model.candidateNames }

    /// The bubble's colour: your messages, the send button, the orbs and (Chat only) the header band.
    private var bubbleHue: Hue { Hue.forID(session.currentBubble?.id) }

    private var header: some View {
        PushedHeader(title: "Chat", backID: "chat-back", onBack: embedded ? nil : { dismiss() }) {
            BubbleNameTag(bubble: session.currentBubble)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        // Chat is the bubble's own room: its band takes the bubble's colour (§8.1).
        .background { FeatureBand(hue: BandScreen.chat.hue(bubble: bubbleHue)).ignoresSafeArea(edges: .top) }
    }

    @ViewBuilder
    private var pagingHeader: some View {
        if model.loadingOlder {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading older messages…")
            }
            .font(.footnote).foregroundStyle(Theme.inkSecondary)
            .padding(.vertical, 10)
            .accessibilityIdentifier("chat-loading-older")
        } else if model.reachedStart && !model.messages.isEmpty {
            Text("That's the start of the chat")
                .font(.rounded(.footnote)).foregroundStyle(Theme.inkSecondary)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Theme.card.opacity(0.7), in: Capsule())
                .padding(.vertical, 10)
                .accessibilityIdentifier("chat-start")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if composerModel.isListOpen {
                MentionStrip(state: composerModel.list, activeIndex: composerModel.activeIndex) { composerModel.pick($0) }
                    .motionTransition(.opacity)
            }
            if photo != nil || preparingPhoto { photoPreview }
            HStack(alignment: .bottom, spacing: 8) {
                Button { pickerTaps += 1; showPicker = true } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Hue.grape.text)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(Theme.field))
                }
                .buttonStyle(.squishIcon)
                .disabled(sending || preparingPhoto)
                .accessibilityLabel(Text("Add a photo"))
                .accessibilityIdentifier("chat-photo")
                Button { pickerTaps += 1; showPollSheet = true } label: {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Hue.grape.text)
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(Theme.field))
                }
                .buttonStyle(.squishIcon)
                .disabled(sending || preparingPhoto || session.currentBubble == nil)
                .accessibilityLabel(Text("Poll"))
                .accessibilityIdentifier("chat-poll")
                MentionTextView(model: composerModel, placeholder: String(localized: "Message"))
                    .overlay(alignment: .topLeading) {
                        if composerModel.text.isEmpty {
                            Text("Message").foregroundStyle(Theme.inkSecondary).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(composerModel.focused ? Theme.focusRing : Theme.fieldBorder, lineWidth: composerModel.focused ? 2 : 1))
                    .animation(Motion.fade, value: composerModel.focused)
                    .accessibilityIdentifier("chat-input")
                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 19, weight: .heavy))
                        .symbolEffect(.bounce, value: sentCount)
                        .foregroundStyle(canSend ? bubbleHue.onFill : Theme.inkSecondary)
                        .frame(width: 48, height: 48)
                        .background {
                            if canSend {
                                Circle().fill(bubbleHue.gradient).shadow(color: bubbleHue.fill.opacity(0.4), radius: 8, y: 4)
                            } else {
                                Circle().fill(Theme.field)
                            }
                        }
                        .scaleEffect(canSend || reduceMotion ? 1 : 0.88)
                        .animation(Motion.resolve(Motion.bouncy, reduceMotion: reduceMotion), value: canSend)
                }
                .buttonStyle(.squishIcon)
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("chat-send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private var photoPreview: some View {
        HStack(spacing: 12) {
            ZStack {
                if let photo, let image = UIImage(data: photo) {
                    Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false)
                } else {
                    Theme.field
                    ProgressView()
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityIdentifier("chat-photo-preview")
            Button(role: .destructive) {
                withAnimation(Motion.snappy) { photo = nil }
            } label: {
                Label("Remove photo", systemImage: "xmark.circle.fill")
                    .font(.rounded(.subheadline))
            }
            .disabled(sending || preparingPhoto)
            .accessibilityIdentifier("chat-photo-remove")
            Spacer()
        }
        .motionTransition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var canSend: Bool {
        !sending && !preparingPhoto && (photo != nil || !composerModel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func preparePhoto(_ picked: PickedPhoto) async {
        preparingPhoto = true
        defer { preparingPhoto = false }
        do {
            let data = try await picked.data()
            let jpeg = try await Task.detached(priority: .userInitiated) {
                try ImageCompression.jpeg(from: data, for: .chat)
            }.value
            withAnimation(Motion.snappy) { photo = jpeg }
        } catch {
            model.error = error.userMessage
        }
    }

    private func send() async {
        // The spans are worked out against the exact text sent (trimmed, capped at 4000 characters).
        let (text, mentions) = composerModel.draft.outgoing()
        let picked = photo
        guard let bubbleID = session.currentBubble?.id, let me = session.userID, !text.isEmpty || picked != nil else { return }
        sending = true
        defer { sending = false }
        // The outbox now holds the message ("Sending…", then sent or "Not sent — tap to retry"), so the
        // composer clears without losing anything. Offline it waits and is sent when the app is back online.
        composerModel.clear()
        photo = nil
        sentCount += 1
        await outbox.enqueue(bubbleID: bubbleID, senderID: me, text: text, photo: picked, mentions: mentions,
                             online: connectivity.status == .online)
    }

    /// "Don't send": drops a pending message and its photo, if it was uploaded already.
    private func discard(_ message: PendingMessage) {
        guard let removed = outbox.discard(message.id), let me = session.userID else { return }
        if let path = removed.photoPath {
            let api = session.api
            Task { await api.removeChatImage(path: path, userID: me) }
        }
    }

    private func vote(_ poll: Poll, _ option: UUID) {
        Interaction.toggle.play()
        Task { await model.vote(poll, option: option, me: session.userID) }
    }

    /// "Close poll": the creator, while it is open.
    private func canClose(_ poll: Poll) -> Bool { poll.creatorId == session.userID && !poll.isClosed }

    private func closePollAction(_ poll: Poll?) -> (() -> Void)? {
        guard let poll, canClose(poll) else { return nil }
        return { pendingClose = poll }
    }

    private func react(_ message: ChatMessage, _ kind: ReactionKind) {
        Task { await model.react(message, kind, me: session.userID) }
    }

    private func delete(_ message: ChatMessage) async {
        guard let me = session.userID else { return }
        await model.delete(message, api: session.api, userID: me)
    }

    /// Moves the read marker to the newest message shown, only while the chat is on screen and the app is active.
    private func markRead() async {
        guard visible, scenePhase == .active, initialIDs != nil,
              let bubbleID = session.currentBubble?.id, let newest = model.messages.last?.id, newest != lastMarked
        else { return }
        lastMarked = newest
        await unread.markRead(bubbleID: bubbleID, messageID: newest)
    }
}

/// Long press: Delete on your own messages; Report / Block on someone else's. Nothing on deleted ones.
private struct ChatMessageMenu: ViewModifier {
    var message: ChatMessage
    var isMine: Bool
    var onReact: (ReactionKind) -> Void
    /// The poll's creator, while it is open.
    var onClosePoll: (() -> Void)? = nil
    var onDelete: () -> Void

    func body(content: Content) -> some View {
        if message.isDeleted {
            content
        } else if isMine {
            content.contextMenu {
                ReactSubmenu(onPick: onReact)
                if let onClosePoll {
                    Button(action: onClosePoll) {
                        Label("Close poll", systemImage: "lock")
                    }
                    .accessibilityIdentifier("poll-close")
                }
                Button(role: .destructive, action: onDelete) {
                    Label("Delete message", systemImage: "trash")
                }
                .accessibilityIdentifier("chat-delete")
            }
        } else {
            content.safetyContextMenu(.message(message), react: onReact)
        }
    }
}

/// "New messages": above the first message from someone else since the last visit.
struct NewMessagesDivider: View {
    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(Hue.coral.fill.opacity(0.5)).frame(height: 1.5)
            Text("New messages")
                .font(.rounded(.caption, weight: .heavy))
                .foregroundStyle(Hue.coral.text)
                .textCase(.uppercase)
                .fixedSize()
            Capsule().fill(Hue.coral.fill.opacity(0.5)).frame(height: 1.5)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat-new-messages")
    }
}

/// A chat photo full screen, pinch to zoom.
private struct PhotoViewer: View {
    var url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure: Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                default: ProgressView().tint(.white)
                }
            }
            .scaleEffect(scale)
            .gesture(MagnifyGesture()
                .onChanged { scale = max(1, min(4, $0.magnification)) }
                .onEnded { _ in withAnimation(Motion.snappy) { scale = 1 } })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(Text("Photo"))
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .padding(16)
            .accessibilityLabel(Text("Close"))
            .accessibilityIdentifier("photo-viewer-close")
        }
    }
}

/// A new chat bubble pops in from its tail corner with a bouncy spring (a plain fade under Reduce Motion).
struct MessagePop: ViewModifier {
    var anchor: UnitPoint
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(enabled: Bool, anchor: UnitPoint) {
        self.anchor = anchor
        _shown = State(initialValue: !enabled)
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.4, anchor: anchor)
            .opacity(shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                withAnimation(Motion.resolve(Motion.bouncy, reduceMotion: reduceMotion)) { shown = true }
            }
    }
}

/// Tap and VoiceOver activation that only exist while `enabled`, so the element has the button trait only then.
private struct RetryOnTap: ViewModifier {
    var enabled: Bool
    var action: () -> Void
    func body(content: Content) -> some View {
        if enabled {
            content
                .onTapGesture(perform: action)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, action)
        } else {
            content.accessibilityRemoveTraits(.isButton)
        }
    }
}

/// Shapes and fills of chat bubbles (design-system.md §8.2), shared by sent and pending messages.
enum ChatBubbleStyle {
    static func shape(isMine: Bool, tail: Bool) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: !isMine && tail ? 6 : 21,
                               bottomTrailingRadius: isMine && tail ? 6 : 21, topTrailingRadius: 21, style: .continuous)
    }

    /// Message text with its links underlined: onFill at 70 % on your messages, the sender's text shade at 60 %
    /// on others' (both ≥ 4.5:1, §8.6).
    /// Message text with its mentions (docs/boolaa-spec.md, "Mentions"): you in a filled grape pill with white
    /// semibold text; a member semibold in the grape text shade on others' messages, or underlined semibold in
    /// the message colour on yours. Mentions are never links; text between them is linkified on its own.
    static func text(_ segments: [Mentions.Segment], isMine: Bool, bubbleHue: Hue, senderHue: Hue) -> AttributedString {
        var out = AttributedString()
        for segment in segments {
            switch segment {
            case .text(let s):
                out += text(s, isMine: isMine, bubbleHue: bubbleHue, senderHue: senderHue)
            case .mention(let s, let style):
                var m = AttributedString(s)
                m.swiftUI.font = .body.weight(.semibold)
                switch style {
                case .me:
                    m.swiftUI.foregroundColor = .white
                    m.swiftUI.backgroundColor = Hue.grape.fill
                case .member:
                    if isMine {
                        m.swiftUI.foregroundColor = bubbleHue.onFill
                        m.swiftUI.underlineStyle = .single
                    } else {
                        m.swiftUI.foregroundColor = Hue.grape.text
                    }
                }
                out += m
            }
        }
        return out
    }

    static func text(_ content: String, isMine: Bool, bubbleHue: Hue, senderHue: Hue) -> AttributedString {
        var text = Linkify.attributed(content)
        let link = isMine ? bubbleHue.onFill : senderHue.text
        for run in text.runs where run.link != nil {
            text[run.range].underlineStyle = nil
            text[run.range].swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: link.opacity(isMine ? 0.7 : 0.6))
        }
        return text
    }
}

/// Your message's fill: the bubble's gradient with its glow, plus the gloss pill (not on photos). `glow` is off
/// while it is sending.
private struct MineBubbleBackground: View {
    var hue: Hue
    var shape: UnevenRoundedRectangle
    var glow = true
    var gloss = true

    var body: some View {
        shape.fill(hue.gradient)
            .overlay(alignment: .topLeading) {
                if gloss {
                    // 26 × 6, white 45 %, −4°, at (14, 3): inside the 10 pt top padding, never touching text.
                    Capsule().fill(.white.opacity(0.45)).frame(width: 26, height: 6)
                        .rotationEffect(.degrees(-4)).offset(x: 14, y: 3)
                        .accessibilityHidden(true)
                }
            }
            .shadow(color: hue.fill.opacity(glow ? 0.4 : 0), radius: 8, y: 4)
    }
}

/// Someone else's fill: their wash over the card, a 3 pt edge in their fill on the leading side (inside the
/// shape) and the level-1 card shadow.
private struct OtherBubbleBackground: View {
    var hue: Hue
    var shape: UnevenRoundedRectangle

    var body: some View {
        shape.fill(Theme.card)
            .overlay(shape.fill(hue.wash))
            .overlay(alignment: .leading) { Rectangle().fill(hue.fill).frame(width: 3) }
            .clipShape(shape)
            .shadow(color: Color(light: Color(hex: 0x2A1B5E, opacity: 0.08), dark: .black.opacity(0.28)), radius: 12, x: 0, y: 6)
    }
}

/// A message the server hasn't confirmed (§8.2). "Sending…": full colours (no dimming, so the text keeps its
/// contrast) without the glow, and a clock + "Sending…". "Not sent": full colours, a 2 pt dangerText outline
/// offset 2, a warning triangle + "Not sent — tap to retry" (tap retries; long press offers Try again / Don't send).
struct PendingMessageRow: View {
    var message: PendingMessage
    var mentionNames: [UUID: String] = [:]
    var hue: Hue = .grape
    var onRetry: () -> Void
    var onDiscard: () -> Void
    @State private var failures = 0
    @ScaledMetric(relativeTo: .body) private var photoSide: CGFloat = 220

    private var failed: Bool { message.state == .failed }
    private var bubbleShape: UnevenRoundedRectangle { ChatBubbleStyle.shape(isMine: true, tail: true) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: 3) {
                VStack(alignment: .leading, spacing: 0) {
                    if let photo = message.photo, let image = UIImage(data: photo) {
                        Color.clear
                            .frame(width: min(photoSide, 300), height: min(photoSide, 300))
                            .overlay { Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false) }
                            .clipped()
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("Photo"))
                            .accessibilityAddTraits(.isImage)
                    }
                    if !message.content.isEmpty {
                        Text(ChatBubbleStyle.text(Mentions.segments(message.content, spans: message.mentions ?? [], me: nil, meName: nil,
                                                                    candidates: mentionNames),
                                                  isMine: true, bubbleHue: hue, senderHue: hue))
                            .tint(hue.onFill)
                            .foregroundStyle(hue.onFill)
                            .padding(.horizontal, 15).padding(.vertical, 10)
                            .frame(maxWidth: message.photo == nil ? nil : min(photoSide, 300), alignment: .leading)
                    }
                }
                .clipShape(bubbleShape)
                .background(MineBubbleBackground(hue: hue, shape: bubbleShape, glow: false, gloss: message.photo == nil))
                .overlay {
                    if failed {
                        bubbleShape.stroke(Theme.dangerText, lineWidth: 2).padding(-3)
                            .accessibilityHidden(true)
                    }
                }
                .padding(failed ? 3 : 0)
                status
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if failed {
                Button(action: onRetry) { Label { Text("Try again") } icon: { Image(systemName: "arrow.clockwise") } }
            }
            Button(role: .destructive, action: onDiscard) {
                Label { Text("Don't send", comment: "Discards a chat message that wasn't sent") } icon: { Image(systemName: "trash") }
            }
        }
        .accessibilityElement(children: .combine)
        // Only a failed message is a button (tap or VoiceOver double tap retries); "Sending…" is plain text.
        // "Try again" / "Don't send" are in the actions rotor.
        .modifier(RetryOnTap(enabled: failed, action: onRetry))
        .accessibilityActions {
            if failed { Button(action: onRetry) { Text("Try again") } }
            Button(action: onDiscard) { Text("Don't send", comment: "Discards a chat message that wasn't sent") }
        }
        .accessibilityIdentifier(failed ? "chat-not-sent" : "chat-sending")
        .onChange(of: failed) { _, now in
            if now {
                failures += 1
                A11y.announce(String(localized: "Not sent — tap to retry", comment: "Under a chat message that failed to send"))
            }
        }
        .haptic(.error, trigger: failures)
    }

    @ViewBuilder private var status: some View {
        if failed {
            Label { Text("Not sent — tap to retry", comment: "Under a chat message that failed to send") }
                icon: { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13, weight: .bold)) }
                .font(.caption.weight(.bold))
                .foregroundStyle(Theme.dangerText)
                .padding(.horizontal, 6)
        } else {
            Label { Text("Sending…", comment: "Under a chat message while it is being sent") }
                icon: { Image(systemName: "clock").font(.system(size: 12)) }
                .font(.caption2).foregroundStyle(Theme.inkSecondary)
                .padding(.horizontal, 6)
        }
    }
}

struct MessageRow: View {
    var message: ChatMessage
    var isMine: Bool
    /// The reader and their current name ("mention of you").
    var me: UUID? = nil
    var meName: String? = nil
    /// Current names of the mention candidates; other mentioned people show the text as written.
    var mentionNames: [UUID: String] = [:]
    /// The current bubble's colour: your own messages wear it (§8.2).
    var bubbleHue: Hue = .grape
    var showAuthor: Bool
    /// Last message of a run from the same sender: gets the "tail" corner and the timestamp.
    var endsGroup = true
    /// Signed URL of the photo (nil while it is being signed).
    var photoURL: URL? = nil
    var onPhotoTap: (URL) -> Void = { _ in }
    /// Reaction chips under the message, read as part of the message.
    var reactions: [ReactionSummary] = []
    /// A poll message with its poll loaded shows the poll card (until then, the question as text).
    var poll: Poll? = nil
    var pollTally: PollTally? = nil
    var onVote: (UUID) -> Void = { _ in }
    var onShowVotes: () -> Void = {}
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var photoSide: CGFloat = 220

    /// What VoiceOver reads for the whole row (sender, text or photo, time, reactions).
    var accessibilityText: String {
        let sender = message.sender?.displayName ?? String(localized: "Someone")
        let label = A11y.chatMessage(sender: sender, isMine: isMine,
                                     text: Mentions.displayed(segments), hasPhoto: message.imagePath != nil, deleted: message.isDeleted,
                                     time: message.createdAt.formatted(date: .omitted, time: .shortened), reactions: reactions)
        return mentionsMe ? A11y.join([A11y.mentionedYou(sender), label]) : label
    }

    /// The text split into plain runs and mentions.
    var segments: [Mentions.Segment] {
        Mentions.segments(message.content, spans: message.mentions ?? [], me: me, meName: meName, candidates: mentionNames)
    }

    /// Someone else's message that mentions the reader: a grape bar on its leading edge and "… mentioned you".
    var mentionsMe: Bool { !isMine && !message.isDeleted && Mentions.mentions(message.mentions ?? [], user: me) }

    /// The poll card replaces the text bubble once the poll is loaded.
    private var pollCard: (Poll, PollTally)? {
        guard !message.isDeleted, let poll, let pollTally else { return nil }
        return (poll, pollTally)
    }

    var body: some View {
        if pollCard != nil {
            row.accessibilityElement(children: .contain)
                .accessibilityIdentifier("message-\(message.id.uuidString)")
        } else {
            row
                // One element per message; the photo and the links inside stay reachable as actions.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: accessibilityText))
                .accessibilityActions {
                    if let photoURL, !message.isDeleted {
                        Button { onPhotoTap(photoURL) } label: { Text("Open photo", comment: "VoiceOver action on a chat message with a photo") }
                    }
                    ForEach(message.isDeleted ? [] : Linkify.urls(in: message.content), id: \.self) { url in
                        Button { openURL(url) } label: { Text(verbatim: url.host() ?? url.absoluteString) }
                    }
                }
                .accessibilityIdentifier("message-\(message.id.uuidString)")
        }
    }

    private var row: some View {
        let hue = Hue.forID(message.senderId)
        let card = pollCard
        return HStack(alignment: .bottom, spacing: 8) {
            if isMine && card == nil { Spacer(minLength: 56) }
            if !isMine {
                if endsGroup { AvatarView(user: message.sender, size: 30) } else { Color.clear.frame(width: 30, height: 1) }
            }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                if showAuthor {
                    Text(isMine ? String(localized: "You", comment: "Author label for your own chat messages") : (message.sender?.displayName ?? String(localized: "Someone")))
                        .font(.rounded(.caption))
                        .foregroundStyle(isMine ? Theme.inkSecondary : hue.text)
                        .padding(.horizontal, 6)
                }
                if message.isDeleted {
                    // Unchanged on every hue: dashed 1.5 hairline, no fill, italic placeholder.
                    Label("This message was deleted", systemImage: "nosign")
                        .font(.subheadline.italic())
                        .foregroundStyle(Theme.inkSecondary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .overlay(bubbleShape.strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        .accessibilityIdentifier("chat-deleted")
                } else if let card {
                    PollCard(poll: card.0, tally: card.1, isMine: isMine, bubbleHue: bubbleHue, senderHue: hue,
                             tail: endsGroup, onVote: onVote, onShowVotes: onShowVotes)
                } else if message.imagePath != nil || !message.content.isEmpty {
                    bubble(senderHue: hue)
                        .overlay(alignment: .leading) {
                            if mentionsMe {
                                Capsule().fill(Hue.grape.fill).frame(width: 3).padding(.vertical, 4).offset(x: -7)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                if endsGroup {
                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2).foregroundStyle(Theme.inkSecondary)
                        .padding(.horizontal, 6)
                }
            }
            if !isMine && card == nil { Spacer(minLength: 56) }
        }
        .padding(.top, showAuthor ? 8 : 0)
    }

    private var bubbleShape: UnevenRoundedRectangle { ChatBubbleStyle.shape(isMine: isMine, tail: endsGroup) }

    /// The bubble: a photo fills it edge to edge, the caption sits below on the fill (§8.2).
    private func bubble(senderHue: Hue) -> some View {
        let hasPhoto = message.imagePath != nil
        let side = min(photoSide, 300)
        return VStack(alignment: .leading, spacing: 0) {
            if hasPhoto { photo(side: side) }
            if !message.content.isEmpty {
                // Links are tappable and open in the browser (no previews in chat).
                Text(ChatBubbleStyle.text(segments, isMine: isMine, bubbleHue: bubbleHue, senderHue: senderHue))
                    .tint(isMine ? bubbleHue.onFill : senderHue.text)
                    .foregroundStyle(isMine ? bubbleHue.onFill : Theme.ink)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .frame(maxWidth: hasPhoto ? side : nil, alignment: .leading)
            }
        }
        // The content is clipped to the bubble (the photo's corners); the fill and its shadow are not.
        .clipShape(bubbleShape)
        .background {
            if isMine {
                MineBubbleBackground(hue: bubbleHue, shape: bubbleShape, gloss: !hasPhoto)
            } else {
                OtherBubbleBackground(hue: senderHue, shape: bubbleShape)
            }
        }
    }

    private func photo(side: CGFloat) -> some View {
        Button {
            if let photoURL { onPhotoTap(photoURL) }
        } label: {
            RemoteImage(url: photoURL?.absoluteString, hue: isMine ? bubbleHue : Hue.forID(message.senderId))
                .frame(width: side, height: side)
        }
        .buttonStyle(.squish)
        .accessibilityLabel(isMine ? Text("Photo") : Text(verbatim: A11y.photoFrom(message.sender?.displayName ?? "")))
        .accessibilityIdentifier("chat-photo-\(message.id.uuidString)")
    }
}
