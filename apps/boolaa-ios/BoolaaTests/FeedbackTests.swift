import Foundation
import Supabase
import Testing
@testable import Boolaa

private func lproj(_ lang: String) throws -> Bundle {
    let path = try #require(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing from Boolaa.app")
    return try #require(Bundle(path: path))
}

/// "Send feedback" (docs/boolaa-spec.md, 20261207100000_feedback.sql).
@Suite("Send feedback")
struct FeedbackTests {
    private let info: [String: Any] = ["CFBundleShortVersionString": "1.5", "CFBundleVersion": "6"]

    @Test func rateLimitMapsToTooMany() {
        let error = PostgrestError(code: "54000", message: "too many feedback")
        #expect(UserFacingError.classify(error) == .tooManyFeedback)
    }

    @Test func checkViolationIsGeneric() {
        let error = PostgrestError(code: "23514", message: "new row for relation \"feedback\" violates check constraint \"feedback_message_check\"")
        #expect(UserFacingError.classify(error) == .generic)
    }

    @Test func payloadTrimsAndFillsEveryColumn() throws {
        let bubble = UUID()
        let payload = try #require(Feedback.payload(kind: .idea, message: "  Dark mode please \n", bubbleID: bubble,
                                                    info: info, language: "ro", device: "iPhone17,1 iOS 26.1"))
        #expect(payload == NewFeedback(kind: .idea, message: "Dark mode please", platform: "ios", appVersion: "1.5 (6)",
                                       locale: "ro", device: "iPhone17,1 iOS 26.1", bubbleId: bubble))
    }

    @Test func emptyMessageHasNoPayload() {
        #expect(Feedback.payload(kind: .problem, message: " \n ", bubbleID: nil, info: info, language: "en", device: "x") == nil)
        #expect(!Feedback.canSend("   "))
        #expect(Feedback.canSend("Hi"))
        #expect(!Feedback.canSend(String(repeating: "a", count: 4001)))
    }

    @Test func payloadEncodesSnakeCaseAndOmitsNilBubble() throws {
        let payload = try #require(Feedback.payload(kind: .problem, message: "Crash", bubbleID: nil, info: info,
                                                    language: "fr", device: "iPhone16,2 iOS 26.0"))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(json["kind"] as? String == "problem")
        #expect(json["platform"] as? String == "ios")
        #expect(json["app_version"] as? String == "1.5 (6)")
        #expect(json["locale"] as? String == "fr")
        #expect(json["device"] as? String == "iPhone16,2 iOS 26.0")
        #expect(json["bubble_id"] == nil)
    }

    @Test func columnsAreCutToTheirLimits() throws {
        let long = String(repeating: "x", count: 200)
        let payload = try #require(Feedback.payload(kind: .problem, message: String(repeating: "m", count: 5000), bubbleID: nil,
                                                    info: ["CFBundleShortVersionString": long, "CFBundleVersion": "1"],
                                                    language: long, device: long))
        #expect(payload.message.count == 4000)
        #expect(payload.appVersion?.count == 40)
        #expect(payload.locale?.count == 16)
        #expect(payload.device?.count == 120)
    }

    @Test func deviceString() {
        #expect(Feedback.deviceDescription(model: "iPhone17,1", systemVersion: "26.1") == "iPhone17,1 iOS 26.1")
        #expect(Feedback.systemVersion(OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)) == "26.1")
        #expect(Feedback.systemVersion(OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 2)) == "26.1.2")
        let current = Feedback.currentDevice
        #expect(current.contains(" iOS "))
        #expect(!Feedback.modelIdentifier.isEmpty)
    }

    @Test func counterShowsNearTheLimit() {
        #expect(!Feedback.showsCounter(String(repeating: "a", count: 100)))
        #expect(Feedback.showsCounter(String(repeating: "a", count: 3700)))
    }

    @Test func translations() throws {
        let ro = try lproj("ro"), fr = try lproj("fr")
        #expect(ro.localizedString(forKey: "Send feedback", value: nil, table: nil) == "Trimite feedback")
        #expect(ro.localizedString(forKey: "Report a problem or suggest an improvement", value: nil, table: nil)
                == "Raportează o problemă sau sugerează o îmbunătățire")
        #expect(fr.localizedString(forKey: "Thanks! We read every message.", value: nil, table: nil) == "Merci\u{202F}! On lit chaque message.")
        #expect(ro.localizedString(forKey: UserFacingError.tooManyFeedback.message.key, value: nil, table: nil)
                == "Ai trimis mult feedback în ultima oră. Încearcă mai târziu.")
    }
}
