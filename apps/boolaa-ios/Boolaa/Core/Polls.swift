import Foundation
import Supabase

// Polls in chat (docs/boolaa-spec.md, "Polls"; supabase/migrations/20261210100000_chat_polls.sql).
// A poll is a chat message with `kind = 'poll'`; its question, options and votes live in their own tables.

/// One row of `poll_options`.
struct PollOption: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let position: Int
    let text: String
}

/// One row of `polls` with its options embedded (`options:poll_options(...)`).
struct Poll: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let messageId: UUID
    let creatorId: UUID
    let question: String
    let multiple: Bool
    var closedAt: Date?
    /// In `position` order once decoded.
    let options: [PollOption]

    enum CodingKeys: String, CodingKey {
        case id, question, multiple, options
        case messageId = "message_id"
        case creatorId = "creator_id"
        case closedAt = "closed_at"
    }

    init(id: UUID, messageId: UUID, creatorId: UUID, question: String, multiple: Bool, closedAt: Date? = nil, options: [PollOption]) {
        self.id = id
        self.messageId = messageId
        self.creatorId = creatorId
        self.question = question
        self.multiple = multiple
        self.closedAt = closedAt
        self.options = options.sorted { $0.position < $1.position }
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  messageId: try c.decode(UUID.self, forKey: .messageId),
                  creatorId: try c.decode(UUID.self, forKey: .creatorId),
                  question: try c.decode(String.self, forKey: .question),
                  multiple: try c.decodeIfPresent(Bool.self, forKey: .multiple) ?? false,
                  closedAt: try c.decodeIfPresent(Date.self, forKey: .closedAt),
                  options: try c.decodeIfPresent([PollOption].self, forKey: .options) ?? [])
    }

    var isClosed: Bool { closedAt != nil }

    static let selectColumns = "id, message_id, creator_id, question, multiple, closed_at, options:poll_options(id, position, text)"
}

/// One row of `poll_votes` (only the columns clients read).
struct PollVote: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let pollId: UUID
    let optionId: UUID
    let userId: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case pollId = "poll_id"
        case optionId = "option_id"
        case userId = "user_id"
    }

    static let selectColumns = "id, poll_id, option_id, user_id"
}

/// One element of `vote_poll`'s answer: the caller's votes after the change.
struct PollVoteResult: Codable, Hashable, Sendable {
    let id: UUID
    let optionId: UUID

    enum CodingKeys: String, CodingKey {
        case id
        case optionId = "option_id"
    }
}

/// `create_poll`'s answer.
struct CreatePollResult: Decodable, Hashable, Sendable {
    let messageId: UUID
    let pollId: UUID

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
        case pollId = "poll_id"
    }
}

/// A realtime UPDATE on `polls` (closing): only what changes.
struct PollClosedRow: Decodable, Sendable {
    let id: UUID
    let closedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case closedAt = "closed_at"
    }
}

/// One option's results.
struct PollOptionTally: Hashable, Sendable, Identifiable {
    let option: PollOption
    let count: Int
    /// votes / distinct voters, 0 when nobody voted.
    let share: Double
    let mine: Bool
    /// Who picked it, in the order the votes were loaded.
    let voters: [UUID]
    var id: UUID { option.id }
    var percent: Int { Int((share * 100).rounded()) }
}

/// A poll's results as shown: per option and the number of distinct voters.
struct PollTally: Hashable, Sendable {
    let options: [PollOptionTally]
    let voters: Int
    var mine: Set<UUID> { Set(options.filter(\.mine).map(\.option.id)) }
}

/// Pure, unit-tested rules.
enum PollRules {
    static let maxQuestion = 200
    static let maxOptionLength = 80
    static let minOptions = 2
    static let maxOptions = 10
    static let chunk = 100
    /// Shown in front of the question in previews (Home, widgets, search).
    static let previewPrefix = "📊 "

    /// The new choice after tapping `option`. Single: the tapped option, or nothing when it was already yours.
    /// Multiple: the tapped option toggles.
    static func nextChoice(current: Set<UUID>, tapped option: UUID, multiple: Bool) -> Set<UUID> {
        if multiple {
            var next = current
            if next.remove(option) == nil { next.insert(option) }
            return next
        }
        return current == [option] ? [] : [option]
    }

    /// The options as sent: trimmed, empty ones dropped.
    static func cleanedOptions(_ options: [String]) -> [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// "Send poll" is enabled once the question and two different options are filled (and nothing is too long).
    static func canSend(question: String, options: [String]) -> Bool {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let opts = cleanedOptions(options)
        guard (1...maxQuestion).contains(q.count), (minOptions...maxOptions).contains(opts.count),
              opts.allSatisfy({ $0.count <= maxOptionLength }) else { return false }
        return Set(opts.map { $0.lowercased() }).count == opts.count
    }

    /// The composer's option fields after an edit: a new empty field appears when the last one gets text
    /// (up to 10); never fewer than 2.
    static func fields(after options: [String]) -> [String] {
        var out = options
        while out.count < minOptions { out.append("") }
        if out.count < maxOptions, let last = out.last, !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append("")
        }
        return out
    }

    /// Removing a field is allowed while more than 2 remain.
    static func canRemove(fieldCount: Int) -> Bool { fieldCount > minOptions }

    /// The preview text of a message: the question with 📊 in front for a poll.
    static func preview(_ content: String, isPoll: Bool) -> String {
        isPoll && !content.isEmpty ? previewPrefix + content : content
    }
}

/// Pure, unit-tested state: the polls and votes held for the chat. Every vote change is by row id, so the
/// realtime echo of our own vote changes nothing.
struct PollSet: Hashable, Sendable {
    private(set) var polls: [UUID: Poll] = [:]
    private var pollOfMessage: [UUID: UUID] = [:]
    private(set) var votes: [UUID: PollVote] = [:]
    /// Vote ids in load / arrival order (voters lists keep it).
    private var order: [UUID] = []

    func poll(forMessage id: UUID) -> Poll? { pollOfMessage[id].flatMap { polls[$0] } }
    func holds(poll id: UUID) -> Bool { polls[id] != nil }
    var pollIDs: [UUID] { Array(polls.keys) }

    /// A fresh load for these messages: their polls and votes are replaced, others are kept.
    mutating func replace(messages: some Sequence<UUID>, polls rows: [Poll], votes voteRows: [PollVote]) {
        for m in messages { dropMessage(m) }
        for p in rows {
            if let old = pollOfMessage[p.messageId], old != p.id { dropPoll(old) }
            dropPoll(p.id)
            polls[p.id] = p
            pollOfMessage[p.messageId] = p.id
        }
        for v in voteRows { insertVote(v) }
    }

    /// Adds a vote of a poll we hold; returns false when it was already there or the poll isn't held.
    @discardableResult
    mutating func insertVote(_ v: PollVote) -> Bool {
        guard polls[v.pollId] != nil, votes[v.id] == nil else { return false }
        // One row per (user, option): a stale row for the same pair (another id) is replaced.
        if let stale = votes.values.first(where: { $0.optionId == v.optionId && $0.userId == v.userId }) { removeVote(id: stale.id) }
        votes[v.id] = v
        order.append(v.id)
        return true
    }

    /// Removes the vote with this id; ids we don't hold change nothing.
    @discardableResult
    mutating func removeVote(id: UUID) -> Bool {
        guard votes.removeValue(forKey: id) != nil else { return false }
        order.removeAll { $0 == id }
        return true
    }

    /// Applies `vote_poll`'s answer: our old rows for that poll go, these are added with our user id.
    mutating func applyMine(poll: UUID, results: [PollVoteResult], me: UUID) {
        for v in votes.values where v.pollId == poll && v.userId == me { removeVote(id: v.id) }
        for r in results { insertVote(PollVote(id: r.id, pollId: poll, optionId: r.optionId, userId: me)) }
    }

    mutating func close(poll: UUID, at date: Date) {
        guard polls[poll] != nil, polls[poll]?.closedAt == nil else { return }
        polls[poll]?.closedAt = date
    }

    /// A deleted message loses its poll.
    mutating func dropMessage(_ message: UUID) {
        guard let id = pollOfMessage[message] else { return }
        dropPoll(id)
    }

    private mutating func dropPoll(_ id: UUID) {
        guard let p = polls.removeValue(forKey: id) else { return }
        if pollOfMessage[p.messageId] == id { pollOfMessage[p.messageId] = nil }
        let gone = Set(votes.values.filter { $0.pollId == id }.map(\.id))
        for v in gone { votes[v] = nil }
        order.removeAll { gone.contains($0) }
    }

    /// The reader's current choice in a poll.
    func mine(poll: UUID, me: UUID?) -> Set<UUID> {
        guard let me else { return [] }
        return Set(votes.values.filter { $0.pollId == poll && $0.userId == me }.map(\.optionId))
    }

    /// Results. `override` is the reader's in-flight choice (optimistic), shown in place of their held votes.
    func tally(poll id: UUID, me: UUID?, override: Set<UUID>? = nil) -> PollTally? {
        guard let poll = polls[id] else { return nil }
        var rows: [(user: UUID, option: UUID)] = order.compactMap { votes[$0] }.filter { $0.pollId == id }.map { ($0.userId, $0.optionId) }
        if let me, let override {
            rows.removeAll { $0.user == me }
            let valid = Set(poll.options.map(\.id))
            rows += poll.options.map(\.id).filter { override.contains($0) && valid.contains($0) }.map { (me, $0) }
        }
        let voters = Set(rows.map(\.user)).count
        let options = poll.options.map { option in
            let users = rows.filter { $0.option == option.id }.map(\.user)
            return PollOptionTally(option: option, count: users.count,
                                   share: voters == 0 ? 0 : Double(users.count) / Double(voters),
                                   mine: me.map { users.contains($0) } ?? false, voters: users)
        }
        return PollTally(options: options, voters: voters)
    }
}

/// The chat's polls: loads, votes (optimistic), closes and applies live changes.
@MainActor
@Observable
final class PollStore {
    private(set) var set = PollSet()
    /// The reader's choice while `vote_poll` is in flight, by poll.
    private(set) var pending: [UUID: Set<UUID>] = [:]

    func poll(forMessage id: UUID) -> Poll? { set.poll(forMessage: id) }

    func tally(_ poll: Poll, me: UUID?) -> PollTally? { set.tally(poll: poll.id, me: me, override: pending[poll.id]) }

    /// Polls (with options) and votes of the poll messages among these, in chunks of 100 ids.
    func load(api: BoolaaAPI, messages: [ChatMessage]) async {
        let ids = messages.filter { $0.isPoll && !$0.isDeleted }.map(\.id)
        guard !ids.isEmpty else { return }
        do {
            let polls = try await api.polls(messageIDs: ids)
            let votes = try await api.pollVotes(pollIDs: polls.map(\.id))
            set.replace(messages: ids, polls: polls, votes: votes)
        } catch {
            // Like reactions: the question still shows as the message text.
        }
    }

    /// Taps an option: the new choice shows at once; a failure reverts it. Returns the user-facing error.
    func vote(api: BoolaaAPI, poll: Poll, option: UUID, me: UUID?) async -> String? {
        guard let me, !poll.isClosed, pending[poll.id] == nil else { return nil }
        let next = PollRules.nextChoice(current: set.mine(poll: poll.id, me: me), tapped: option, multiple: poll.multiple)
        pending[poll.id] = next
        defer { pending[poll.id] = nil }
        do {
            let ordered = poll.options.map(\.id).filter { next.contains($0) }
            let results = try await api.votePoll(pollID: poll.id, optionIDs: ordered)
            set.applyMine(poll: poll.id, results: results, me: me)
            return nil
        } catch {
            if UserFacingError.classify(error) == .pollClosed { set.close(poll: poll.id, at: .now) }
            return error.userMessage
        }
    }

    func close(api: BoolaaAPI, poll: Poll) async -> String? {
        do {
            let at = try await api.closePoll(pollID: poll.id)
            set.close(poll: poll.id, at: at)
            return nil
        } catch {
            return error.userMessage
        }
    }

    func liveClosed(_ row: PollClosedRow) {
        if let at = row.closedAt { set.close(poll: row.id, at: at) }
    }

    func liveInsert(_ v: PollVote) { set.insertVote(v) }
    func liveDelete(id: UUID) { set.removeVote(id: id) }
    func dropMessage(_ id: UUID) { set.dropMessage(id) }

    /// Adds the polls UPDATE (closing, filtered by bubble) and poll_votes INSERT (by bubble) / DELETE (only the
    /// id, unfiltered) streams to the chat's channel. Call before `subscribe`; run the closure in the task group.
    func streams(on channel: RealtimeChannelV2, bubbleID: UUID) -> @Sendable () async -> Void {
        let filter = RealtimePostgresFilter.eq("bubble_id", value: bubbleID)
        let updates = channel.postgresChange(UpdateAction.self, schema: "public", table: "polls", filter: filter)
        let inserts = channel.postgresChange(InsertAction.self, schema: "public", table: "poll_votes", filter: filter)
        let deletes = channel.postgresChange(DeleteAction.self, schema: "public", table: "poll_votes")
        return { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await action in updates {
                        guard let row = try? action.decodeRecord(as: PollClosedRow.self, decoder: BoolaaJSON.decoder) else { continue }
                        await MainActor.run { self?.liveClosed(row) }
                    }
                }
                group.addTask {
                    for await action in inserts {
                        guard let v = try? action.decodeRecord(as: PollVote.self, decoder: BoolaaJSON.decoder) else { continue }
                        await MainActor.run { self?.liveInsert(v) }
                    }
                }
                group.addTask {
                    for await action in deletes {
                        guard let id = LiveChanges.id(of: action.oldRecord) else { continue }
                        await MainActor.run { self?.liveDelete(id: id) }
                    }
                }
            }
        }
    }
}

extension ChatMessage {
    var isPoll: Bool { kind == "poll" }
    /// What previews show (Home, widgets, search): the text, with 📊 in front of a poll's question.
    var previewText: String { PollRules.preview(content, isPoll: isPoll) }
}

extension BoolaaAPI {
    /// Raises "invalid poll" (mapped) or "poll not found" (generic).
    func createPoll(bubbleID: UUID, question: String, options: [String], multiple: Bool) async throws -> CreatePollResult {
        struct Params: Encodable { let p_bubble_id: UUID; let p_question: String; let p_options: [String]; let p_multiple: Bool }
        return try await client.rpc("create_poll", params: Params(p_bubble_id: bubbleID, p_question: question,
                                                                  p_options: options, p_multiple: multiple))
            .execute().value
    }

    /// Replaces the caller's choice (`[]` takes the vote back); returns their votes. Raises "poll closed" (mapped),
    /// "poll not found" / "invalid poll vote" (generic).
    func votePoll(pollID: UUID, optionIDs: [UUID]) async throws -> [PollVoteResult] {
        struct Params: Encodable { let p_poll_id: UUID; let p_option_ids: [UUID] }
        return try await client.rpc("vote_poll", params: Params(p_poll_id: pollID, p_option_ids: optionIDs)).execute().value
    }

    /// Creator only; returns `closed_at`. Raises "only the poll creator can close it" (generic).
    func closePoll(pollID: UUID) async throws -> Date {
        struct Params: Encodable { let p_poll_id: UUID }
        return try await client.rpc("close_poll", params: Params(p_poll_id: pollID)).execute().value
    }

    func polls(messageIDs: [UUID]) async throws -> [Poll] {
        var all: [Poll] = []
        for start in stride(from: 0, to: messageIDs.count, by: PollRules.chunk) {
            let chunk = Array(messageIDs[start..<min(start + PollRules.chunk, messageIDs.count)])
            let rows: [Poll] = try await client.from("polls").select(Poll.selectColumns).in("message_id", values: chunk).execute().value
            all += rows
        }
        return all
    }

    func pollVotes(pollIDs: [UUID]) async throws -> [PollVote] {
        var all: [PollVote] = []
        for start in stride(from: 0, to: pollIDs.count, by: PollRules.chunk) {
            let chunk = Array(pollIDs[start..<min(start + PollRules.chunk, pollIDs.count)])
            let rows: [PollVote] = try await client.from("poll_votes").select(PollVote.selectColumns).in("poll_id", values: chunk).execute().value
            all += rows
        }
        return all
    }

    /// Which of these messages are polls (search results don't carry the kind).
    func pollMessageIDs(among messageIDs: [UUID]) async throws -> Set<UUID> {
        guard !messageIDs.isEmpty else { return [] }
        struct Row: Decodable { let message_id: UUID }
        var out: Set<UUID> = []
        for start in stride(from: 0, to: messageIDs.count, by: PollRules.chunk) {
            let chunk = Array(messageIDs[start..<min(start + PollRules.chunk, messageIDs.count)])
            let rows: [Row] = try await client.from("polls").select("message_id").in("message_id", values: chunk).execute().value
            out.formUnion(rows.map(\.message_id))
        }
        return out
    }
}
