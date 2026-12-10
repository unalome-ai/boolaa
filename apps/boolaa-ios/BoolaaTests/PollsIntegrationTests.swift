import Foundation
import Supabase
import Testing
@testable import Boolaa

/// Polls against the local backend (20261210100000_chat_polls.sql). A throwaway bubble owned by Alice and joined
/// by Bob; both leave at the end, which deletes the bubble and everything in it.
@Suite("Polls (local backend)", .serialized)
struct PollsIntegrationTests {
    private func signedInAPI(_ email: String) async throws -> BoolaaAPI {
        let client = Backend.makeClient(config: try AppConfig.load(), authStorage: InMemoryAuthStorage())
        try await client.auth.signIn(email: email, password: "password123")
        return BoolaaAPI(client: client)
    }

    @MainActor
    private func eventually(_ timeout: Duration = .seconds(10), _ check: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if check() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return check()
    }

    @MainActor
    @Test(.timeLimit(.minutes(2)))
    func createVoteLiveCloseDelete() async throws {
        let alice = try await signedInAPI("alice@boolaa.test")
        let bob = try await signedInAPI("bob@boolaa.test")
        let bubble = try await alice.createBubble(name: "zz poll \(UUID().uuidString.prefix(6))", description: nil, maxSize: 4)
        let request = try await bob.requestToJoin(inviteCode: bubble.inviteCode)
        _ = try await alice.approveJoinRequest(id: request.id)
        defer {
            Task {
                try? await bob.leaveBubble(bubbleID: bubble.id, userID: Seed.bob)
                try? await alice.leaveBubble(bubbleID: bubble.id, userID: Seed.alice)
            }
        }

        // Refused: one option, duplicates (case-insensitive).
        do {
            _ = try await alice.createPoll(bubbleID: bubble.id, question: "Q", options: ["Pizza", "pizza"], multiple: false)
            Issue.record("duplicate options were accepted")
        } catch {
            #expect(UserFacingError.classify(error) == .invalidPoll)
        }

        let created = try await alice.createPoll(bubbleID: bubble.id, question: " Pizza or sushi? ",
                                                 options: ["Pizza", " Sushi ", ""], multiple: false)
        let message = try #require(try await alice.chatPage(bubbleID: bubble.id, beforeID: nil).first { $0.id == created.messageId })
        #expect(message.isPoll && message.content == "Pizza or sushi?")

        // Alice's store loads the poll and listens like the chat does.
        let store = PollStore()
        await store.load(api: alice, messages: [message])
        let poll = try #require(store.poll(forMessage: message.id))
        #expect(poll.id == created.pollId && poll.options.map(\.text) == ["Pizza", "Sushi"] && !poll.multiple)
        let channel = alice.client.realtimeV2.channel("chat:\(bubble.id.uuidString.lowercased())")
        let run = store.streams(on: channel, bubbleID: bubble.id)
        try await channel.subscribeWithError()
        let listener = Task { await run() }
        defer { listener.cancel(); Task { await alice.client.realtimeV2.removeChannel(channel) } }
        try await Task.sleep(for: .seconds(1.5))

        // Bob votes Sushi, then switches to Pizza: INSERT and DELETE arrive live.
        let pizza = poll.options[0].id, sushi = poll.options[1].id
        _ = try await bob.votePoll(pollID: poll.id, optionIDs: [sushi])
        #expect(await eventually { store.tally(poll, me: Seed.alice)?.options.map(\.count) == [0, 1] }, "Bob's vote arrives live")
        _ = try await bob.votePoll(pollID: poll.id, optionIDs: [pizza])
        #expect(await eventually { store.tally(poll, me: Seed.alice)?.options.map(\.count) == [1, 0] }, "the switch arrives live")

        // Alice votes through the store (applied at once), switches, takes it back.
        #expect(await store.vote(api: alice, poll: poll, option: sushi, me: Seed.alice) == nil)
        #expect(store.tally(poll, me: Seed.alice)?.mine == [sushi])
        #expect(store.tally(poll, me: Seed.alice)?.voters == 2)
        #expect(await store.vote(api: alice, poll: poll, option: sushi, me: Seed.alice) == nil)
        #expect(store.tally(poll, me: Seed.alice)?.mine == [])
        #expect(await store.vote(api: alice, poll: poll, option: pizza, me: Seed.alice) == nil)
        try await Task.sleep(for: .seconds(1)) // echoes change nothing
        #expect(store.tally(poll, me: Seed.alice)?.options.map(\.count) == [2, 0])
        await store.load(api: alice, messages: [message])
        #expect(store.tally(poll, me: Seed.alice)?.options.map(\.count) == [2, 0], "load agrees")

        // Several options on a single-choice poll: generic.
        do {
            _ = try await bob.votePoll(pollID: poll.id, optionIDs: [pizza, sushi])
            Issue.record("two options on a single-choice poll were accepted")
        } catch {
            #expect(UserFacingError.classify(error) == .generic)
        }

        // Only the creator closes it; the close arrives live; then votes are refused.
        await #expect(throws: (any Error).self) { _ = try await bob.closePoll(pollID: poll.id) }
        let closedAt = try await alice.closePoll(pollID: poll.id)
        #expect(closedAt <= Date.now.addingTimeInterval(60))
        do {
            _ = try await bob.votePoll(pollID: poll.id, optionIDs: [sushi])
            Issue.record("a closed poll took a vote")
        } catch {
            #expect(UserFacingError.classify(error) == .pollClosed)
        }
        let bobStore = PollStore()
        await bobStore.load(api: bob, messages: [message])
        #expect(bobStore.poll(forMessage: message.id)?.isClosed == true)
        #expect(await eventually { store.poll(forMessage: message.id)?.isClosed == true }, "closing arrives live")

        // Deleting the message deletes the poll.
        _ = try await alice.deleteChatMessage(id: message.id)
        #expect(try await alice.polls(messageIDs: [message.id]).isEmpty)
        listener.cancel()
        await alice.client.realtimeV2.removeChannel(channel)
        try? await bob.leaveBubble(bubbleID: bubble.id, userID: Seed.bob)
        try? await alice.leaveBubble(bubbleID: bubble.id, userID: Seed.alice)
    }
}
