import Foundation
import Supabase
import Testing
import UIKit
@testable import Boolaa

@Suite("Invite links: parsing")
struct InviteLinkParsingTests {
    @Test(arguments: [
        ("https://boolaa.ro/join/FLAT2026", "FLAT2026"),
        ("https://boolaa.ro/join/flat2026", "FLAT2026"),
        ("https://boolaa.ro/join/FLAT2026/", "FLAT2026"),
        ("https://boolaa.ro/join/FLAT2026?utm_source=whatsapp", "FLAT2026"),
        ("https://www.boolaa.ro/join/K7M2-QX9P-RT", "K7M2QX9PRT"),
        ("https://BOOLAA.RO/JOIN/abcd", "ABCD"),
        ("https://boolaa.ro/join/ab%20cd", "ABCD"),
        ("boolaa://join/climb123", "CLIMB123"),
        ("ro.boolaa.app://join/CLIMB123", "CLIMB123"),
        ("BOOLAA://join/CLIMB123", "CLIMB123"),
    ])
    func acceptsInviteLinks(raw: String, expected: String) throws {
        #expect(InviteLink.code(from: try #require(URL(string: raw))) == expected)
    }

    @Test(arguments: [
        "ro.boolaa.app://auth/callback?code=abc",           // OAuth / email-link callback
        "ro.boolaa.app://auth/callback",
        "https://evil.example/join/FLAT2026",               // other host
        "https://boolaa.ro.evil.example/join/FLAT2026",
        "http://boolaa.ro/join/FLAT2026",                   // not https
        "https://boolaa.ro/FLAT2026",                       // wrong path
        "https://boolaa.ro/join",
        "https://boolaa.ro/join/",
        "https://boolaa.ro/join/FLAT2026/extra",
        "https://boolaa.ro/invite/FLAT2026",
        "https://boolaa.ro/join/ABC",                       // too short
        "https://boolaa.ro/join/\(String(repeating: "A", count: 33))", // too long
        "https://boolaa.ro/join/FL%C4%82T2026",             // non-ASCII letter
        "https://boolaa.ro/join/FLAT_2026",                 // underscore
        "boolaa://events/FLAT2026",
        "boolaa://join",
        "boolaa://join/FLAT2026/x",
        "mailto:join@boolaa.ro",
        "com.googleusercontent.apps.123://oauth2redirect",
    ])
    func rejectsEverythingElse(raw: String) throws {
        #expect(InviteLink.code(from: try #require(URL(string: raw))) == nil, "\(raw)")
    }

    @Test func normalisation() {
        #expect(InviteLink.normalize(" k7m2 qx9p-rt ") == "K7M2QX9PRT")
        #expect(InviteLink.normalize("abcd") == "ABCD")
        #expect(InviteLink.normalize("abc") == nil)
        #expect(InviteLink.normalize(String(repeating: "9", count: 32)) != nil)
        #expect(InviteLink.normalize(String(repeating: "9", count: 33)) == nil)
        #expect(InviteLink.normalize("ABCD!") == nil)
        #expect(InviteLink.normalize("ÀBCD") == nil)
    }

    @Test func buildsProductionLinks() {
        #expect(InviteLink.url(for: "FLAT2026").absoluteString == "https://boolaa.ro/join/FLAT2026")
        #expect(InviteLink.url(for: "k7m2-qx9p").absoluteString == "https://boolaa.ro/join/K7M2QX9P")
        // Round trip.
        #expect(InviteLink.code(from: InviteLink.url(for: "CLIMB123")) == "CLIMB123")
    }

    @Test func linksCarryTheInvitersFirstName() throws {
        #expect(InviteLink.url(for: "FLAT2026", from: "Ana").absoluteString == "https://boolaa.ro/join/FLAT2026?from=Ana")
        #expect(InviteLink.url(for: "FLAT2026", from: nil).absoluteString == "https://boolaa.ro/join/FLAT2026")
        #expect(InviteLink.url(for: "FLAT2026", from: "").absoluteString == "https://boolaa.ro/join/FLAT2026")
        #expect(InviteLink.url(for: "FLAT2026", from: "  \n ").absoluteString == "https://boolaa.ro/join/FLAT2026")
        // URL-encoded, also the characters a query treats specially.
        #expect(InviteLink.url(for: "FLAT2026", from: "Ștefan").absoluteString == "https://boolaa.ro/join/FLAT2026?from=%C8%98tefan")
        #expect(InviteLink.url(for: "FLAT2026", from: "A&b=c+d#e").absoluteString == "https://boolaa.ro/join/FLAT2026?from=A%26b%3Dc%2Bd%23e")
        // Round trip: the code and the name come back out.
        let url = InviteLink.url(for: "k7m2-qx9p", from: "Zoë & Co")
        #expect(InviteLink.code(from: url) == "K7M2QX9P")
        #expect(InviteLink.from(url) == "Zoë & Co")
    }

    @Test func firstNameForSharing() {
        #expect(InviteLink.firstName(of: "  Ana Maria Pop ") == "Ana")
        #expect(InviteLink.firstName(of: "Ana\tMaria") == "Ana")
        #expect(InviteLink.firstName(of: "Cher") == "Cher")
        #expect(InviteLink.firstName(of: "") == nil)
        #expect(InviteLink.firstName(of: "   ") == nil)
        #expect(InviteLink.firstName(of: nil) == nil)
        #expect(InviteLink.firstName(of: String(repeating: "x", count: 40) + " Pop") == String(repeating: "x", count: 30))
    }

    @Test(arguments: [
        ("https://boolaa.ro/join/FLAT2026?from=Ana", "FLAT2026", "Ana"),
        ("https://boolaa.ro/join/flat2026?from=Ana%20Maria", "FLAT2026", "Ana Maria"),
        ("https://boolaa.ro/join/FLAT2026/?from=%C8%98tefan&utm_source=whatsapp", "FLAT2026", "Ștefan"),
        ("https://www.boolaa.ro/join/K7M2-QX9P-RT?utm_source=x&from=Bob", "K7M2QX9PRT", "Bob"),
        ("boolaa://join/CLIMB123?from=Carol", "CLIMB123", "Carol"),
        ("ro.boolaa.app://join/CLIMB123?from=Carol", "CLIMB123", "Carol"),
    ])
    func parsesLinksWithTheQuery(raw: String, code: String, from: String) throws {
        let url = try #require(URL(string: raw))
        #expect(InviteLink.code(from: url) == code)
        #expect(InviteLink.from(url) == from)
    }

    @Test(arguments: [
        "https://boolaa.ro/join/FLAT2026",
        "https://boolaa.ro/join/FLAT2026?from=",
        "https://boolaa.ro/join/FLAT2026?from=%20%20",
        "https://boolaa.ro/join/FLAT2026?from=%0A%09",
        "https://boolaa.ro/join/FLAT2026?from=%E2%80%8B",       // zero-width space only
        "https://boolaa.ro/join/FLAT2026?name=Ana",
    ])
    func ignoresAnEmptyFrom(raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(InviteLink.code(from: url) == "FLAT2026")
        #expect(InviteLink.from(url) == nil)
    }

    @Test func sanitisesFrom() {
        #expect(InviteLink.sanitizeFrom("  Ana  ") == "Ana")
        #expect(InviteLink.sanitizeFrom("Ana \n\t  Maria") == "Ana Maria")
        #expect(InviteLink.sanitizeFrom("A\u{0000}n\u{0007}a\u{007F}") == "Ana")
        // Bidi overrides and zero-width characters can't disguise the label; emoji sequences survive.
        #expect(InviteLink.sanitizeFrom("\u{202E}Ana\u{200B}") == "Ana")
        #expect(InviteLink.sanitizeFrom("Ana 👩‍💻") == "Ana 👩‍💻")
        // At most 30 characters, without a trailing space after the cut.
        #expect(InviteLink.sanitizeFrom(String(repeating: "a", count: 45)) == String(repeating: "a", count: 30))
        #expect(InviteLink.sanitizeFrom(String(repeating: "a", count: 29) + " bcd") == String(repeating: "a", count: 29))
        // Markup stays literal text (rendered verbatim).
        #expect(InviteLink.sanitizeFrom("**Bob** <b>") == "**Bob** <b>")
        #expect(InviteLink.sanitizeFrom("") == nil)
        #expect(InviteLink.sanitizeFrom(" \u{0001} ") == nil)
        #expect(InviteLink.sanitizeFrom(nil) == nil)
    }

    @Test func qrCodeIsCrispAndSquare() throws {
        let image = try #require(InviteLink.qrImage(for: "https://boolaa.ro/join/K7M2QX9PRT", scale: 10))
        let cg = try #require(image.cgImage)
        #expect(cg.width == cg.height)
        #expect(cg.width >= 210 && cg.width % 10 == 0) // whole modules, scaled without smoothing
    }

    @Test func previewDecodes() throws {
        let json = #"[{"bubble_id":null,"name":"Flatmates","logo":null,"member_count":2,"max_size":8,"status":"pending"}]"#
        let rows = try BoolaaJSON.decoder.decode([InvitePreview].self, from: Data(json.utf8))
        #expect(rows == [InvitePreview(bubbleId: nil, name: "Flatmates", logo: nil, memberCount: 2, maxSize: 8, status: .pending)])
    }
}

@MainActor
@Suite("Invite links: session")
struct InviteLinkSessionTests {
    @Test func storesPendingInviteAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: "invite-test-\(UUID().uuidString)"))
        let api = BoolaaAPI(client: Backend.makeClient(config: try AppConfig.load(), authStorage: InMemoryAuthStorage()))
        let device = DeviceIdentity(id: DeviceIdentity.generateID(), label: "test")
        let store = SessionStore(api: api, device: device, defaults: defaults)
        #expect(store.handleInviteURL(URL(string: "https://boolaa.ro/join/abcd-efgh")!))
        #expect(store.pendingInviteCode == "ABCDEFGH")
        #expect(!store.handleInviteURL(URL(string: "ro.boolaa.app://auth/callback?code=x")!))
        #expect(store.pendingInviteCode == "ABCDEFGH")
        // Signed out: never shown over sign-in.
        #expect(store.inviteToShow == nil)
        let relaunched = SessionStore(api: api, device: device, defaults: defaults)
        #expect(relaunched.pendingInviteCode == "ABCDEFGH")
        relaunched.pendingInviteCode = nil
        #expect(SessionStore(api: api, device: device, defaults: defaults).pendingInviteCode == nil)
    }

    @Test func keepsTheInvitersNameWithThePendingCode() throws {
        let defaults = try #require(UserDefaults(suiteName: "invite-test-\(UUID().uuidString)"))
        let api = BoolaaAPI(client: Backend.makeClient(config: try AppConfig.load(), authStorage: InMemoryAuthStorage()))
        let device = DeviceIdentity(id: DeviceIdentity.generateID(), label: "test")
        let store = SessionStore(api: api, device: device, defaults: defaults)
        #expect(store.handleInviteURL(URL(string: "https://boolaa.ro/join/abcd-efgh?from=Ana%0A%20Maria")!))
        #expect(store.pendingInviteCode == "ABCDEFGH")
        #expect(store.pendingInviteFrom == "Ana Maria")
        #expect(SessionStore(api: api, device: device, defaults: defaults).pendingInviteFrom == "Ana Maria")
        // A link without a name replaces the old name.
        #expect(store.handleInviteURL(URL(string: "https://boolaa.ro/join/WXYZ1234")!))
        #expect(store.pendingInviteFrom == nil)
        #expect(store.handleInviteURL(URL(string: "boolaa://join/WXYZ1234?from=Bob")!))
        #expect(store.pendingInviteFrom == "Bob")
        // Dismissing the preview drops both.
        store.pendingInviteCode = nil
        #expect(store.pendingInviteFrom == nil)
        #expect(SessionStore(api: api, device: device, defaults: defaults).pendingInviteFrom == nil)
    }

    /// Once the preview is on screen    /// Once the preview is on screen the code is no longer persisted: closing the app with the sheet open
    /// must not bring the same preview back on every launch. It stays in memory until dismissed.
    @Test func shownInviteIsNotRestoredAfterRelaunch() throws {
        let defaults = try #require(UserDefaults(suiteName: "invite-test-\(UUID().uuidString)"))
        let api = BoolaaAPI(client: Backend.makeClient(config: try AppConfig.load(), authStorage: InMemoryAuthStorage()))
        let device = DeviceIdentity(id: DeviceIdentity.generateID(), label: "test")
        let store = SessionStore(api: api, device: device, defaults: defaults)
        #expect(store.handleInviteURL(URL(string: "boolaa://join/ABCDEFGH")!))
        store.inviteShown()
        #expect(store.pendingInviteCode == "ABCDEFGH")
        #expect(SessionStore(api: api, device: device, defaults: defaults).pendingInviteCode == nil)
    }
}

@Suite("Invite links: errors and strings")
struct InviteLinkStringTests {
    @Test func backendErrorsMap() {
        #expect(UserFacingError.classify(PostgrestError(code: "54000", message: "too many attempts")) == .tooManyInviteAttempts)
        #expect(UserFacingError.classify(PostgrestError(message: "only the owner can change the invite code")) == .ownerOnlyRotate)
    }

    @Test func translated() throws {
        let path = try #require(Bundle.main.path(forResource: "ro", ofType: "lproj"))
        let ro = try #require(Bundle(path: path))
        #expect(String(localized: "Open bubble", bundle: ro) == "Deschide bula")
        #expect(String(localized: "Join my bubble “\("Flat")” on Boolaa: \("https://boolaa.ro/join/X") (invite code \("X"))", bundle: ro)
                == "Intră în bula mea „Flat” pe Boolaa: https://boolaa.ro/join/X (codul de invitație X)")
    }

    @Test(arguments: [
        ("en", "Ana invited you to join “Flat”.", "Invite friends", "It's just you here. Invite your friends!"),
        ("ro", "Ana te-a invitat în bula „Flat”.", "Invită prieteni", "Deocamdată ești doar tu aici. Invită-ți prietenii!"),
        ("fr", "Ana t'a invité à rejoindre « Flat ».", "Inviter des amis", "Pour l'instant, il n'y a que toi ici. Invite tes amis\u{202F}!"),
        ("es", "Ana te ha invitado a unirte a «Flat».", "Invitar amigos", "Por ahora solo estás tú. ¡Invita a tus amigos!"),
        ("it", "Ana ti ha invitato a entrare in «Flat».", "Invita amici", "Per ora ci sei solo tu. Invita i tuoi amici!"),
    ])
    func inviteStringsInEveryLanguage(lang: String, invited: String, title: String, alone: String) throws {
        let path = try #require(Bundle.main.path(forResource: lang, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        #expect(String(localized: "\("Ana") invited you to join “\("Flat")”.", bundle: bundle) == invited)
        #expect(String(localized: "Invite friends", bundle: bundle) == title)
        #expect(String(localized: "It's just you here. Invite your friends!", bundle: bundle) == alone)
        #expect(lang == "en" || String(localized: "Invite", bundle: bundle) != "Invite")
        let body = String(localized: "Anyone with this link or code can ask to join. Members approve each request.", bundle: bundle)
        #expect(lang == "en" || body != "Anyone with this link or code can ask to join. Members approve each request.")
    }
}

/// get_invite_preview / rotate_invite_code (migration 20261123140000) against the local backend. A throwaway
/// bubble owned by Alice; Bob previews it. Seeded bubbles' codes are never rotated.
@Suite("Invite links (local backend)", .serialized)
struct InviteLinkIntegrationTests {
    private func signedInAPI(_ email: String) async throws -> BoolaaAPI {
        let client = Backend.makeClient(config: try AppConfig.load(), authStorage: InMemoryAuthStorage())
        try await client.auth.signIn(email: email, password: "password123")
        return BoolaaAPI(client: client)
    }

    private func expectMapped(_ expected: UserFacingError, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected \(expected)")
        } catch {
            #expect(UserFacingError.classify(error) == expected)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func previewRequestAndRotate() async throws {
        let alice = try await signedInAPI("alice@boolaa.test")
        let bob = try await signedInAPI("bob@boolaa.test")
        let bubble = try await alice.createBubble(name: "zz invite \(UUID().uuidString.prefix(6))", description: nil, maxSize: 5)
        defer {
            let alice = alice, bob = bob
            Task {
                try? await bob.client.from("join_requests").delete().eq("bubble_id", value: bubble.id).eq("user_id", value: Seed.bob).execute()
                try? await alice.leaveBubble(bubbleID: bubble.id, userID: Seed.alice)
            }
        }

        // A non-member sees name, size and status, never the bubble id.
        let open = try #require(try await bob.invitePreview(code: InviteLink.url(for: bubble.inviteCode).lastPathComponent.lowercased()))
        #expect(open == InvitePreview(bubbleId: nil, name: bubble.name, logo: nil, memberCount: 1, maxSize: 5, status: .open))

        // The member sees the id (to switch to it).
        let mine = try #require(try await alice.invitePreview(code: bubble.inviteCode))
        #expect(mine.status == .member && mine.bubbleId == bubble.id)

        // Requesting goes through the normal vote: Bob is pending, not a member.
        _ = try await bob.requestToJoin(inviteCode: bubble.inviteCode)
        #expect(try await bob.invitePreview(code: bubble.inviteCode)?.status == .pending)

        // Only the owner rotates; a plain UPDATE of the code is refused.
        await expectMapped(.ownerOnlyRotate) { _ = try await bob.rotateInviteCode(bubbleID: bubble.id) }
        await expectMapped(.permissionDenied) {
            try await alice.client.from("bubbles").update(["invite_code": "AAAA1111"]).eq("id", value: bubble.id).execute()
        }
        let newCode = try await alice.rotateInviteCode(bubbleID: bubble.id)
        #expect(newCode != bubble.inviteCode && newCode.count == 10 && InviteLink.normalize(newCode) == newCode)

        // The old code is dead (link, QR and typed code alike); the new one works and Bob's request survived.
        // (Checked through request_to_join only: an unknown-code preview would count towards the seeded
        // user's hourly throttle, shared with other test suites. The backend Deno tests cover that path.)
        await expectMapped(.invalidInviteCode) { _ = try await bob.requestToJoin(inviteCode: bubble.inviteCode) }
        #expect(try await bob.invitePreview(code: newCode)?.status == .pending)
    }
}
