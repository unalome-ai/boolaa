import Foundation

/// "Send feedback" (docs/boolaa-spec.md, migration 20261207100000_feedback.sql): a problem report or an idea,
/// inserted into `feedback` with `return=minimal` (clients can insert but read nothing back).
enum FeedbackKind: String, CaseIterable, Codable, Sendable {
    case problem, idea

    var label: LocalizedStringResource {
        switch self {
        case .problem: LocalizedStringResource("Report a problem", comment: "Send feedback: segmented option")
        case .idea: LocalizedStringResource("Suggest an improvement", comment: "Send feedback: segmented option")
        }
    }

    var placeholder: LocalizedStringResource {
        switch self {
        case .problem: LocalizedStringResource("What happened? What did you expect?", comment: "Send feedback: placeholder for a problem")
        case .idea: LocalizedStringResource("What would make Boolaa better for you?", comment: "Send feedback: placeholder for an idea")
        }
    }
}

/// One `feedback` row. `user_id` defaults to `auth.uid()` on the server; a nil bubble is omitted (null).
struct NewFeedback: Encodable, Equatable, Sendable {
    let kind: FeedbackKind
    let message: String
    let platform: String
    let appVersion: String?
    let locale: String?
    let device: String?
    let bubbleId: UUID?

    enum CodingKeys: String, CodingKey {
        case kind, message, platform, locale, device
        case appVersion = "app_version"
        case bubbleId = "bubble_id"
    }
}

enum Feedback {
    /// The column's check: 1–4000 characters after trimming.
    static let maxMessage = 4000
    /// The counter shows from here on ("a counter near the limit").
    static let counterFrom = 3600

    nonisolated static func trimmed(_ message: String) -> String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func canSend(_ message: String) -> Bool {
        let count = trimmed(message).count
        return count > 0 && count <= maxMessage
    }

    nonisolated static func showsCounter(_ message: String) -> Bool { message.count >= counterFrom }

    /// The row to insert, with every column cut to its limit. Nil when the message is empty after trimming.
    nonisolated static func payload(kind: FeedbackKind, message: String, bubbleID: UUID?,
                                    info: [String: Any]? = Bundle.main.infoDictionary,
                                    language: String, device: String) -> NewFeedback? {
        let text = trimmed(message)
        guard !text.isEmpty else { return nil }
        return NewFeedback(kind: kind, message: String(text.prefix(maxMessage)), platform: "ios",
                           appVersion: appVersion(info), locale: String(language.prefix(16)),
                           device: String(device.prefix(120)), bubbleId: bubbleID)
    }

    /// `CFBundleShortVersionString (CFBundleVersion)`, e.g. "1.5 (6)", at most 40 characters.
    nonisolated static func appVersion(_ info: [String: Any]?) -> String? {
        guard let short = info?["CFBundleShortVersionString"] as? String else { return nil }
        let build = info?["CFBundleVersion"] as? String
        return String((build.map { "\(short) (\($0))" } ?? short).prefix(40))
    }

    /// "<model identifier> iOS <version>", e.g. "iPhone17,1 iOS 26.1", at most 120 characters.
    nonisolated static func deviceDescription(model: String, systemVersion: String) -> String {
        String("\(model) iOS \(systemVersion)".prefix(120))
    }

    /// This device: the hardware model identifier (`utsname.machine`; on the simulator, the simulated model)
    /// and the OS version.
    nonisolated static var currentDevice: String {
        deviceDescription(model: modelIdentifier, systemVersion: systemVersion(ProcessInfo.processInfo.operatingSystemVersion))
    }

    nonisolated static var modelIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// "26.1" or "26.1.2" (the patch only when it isn't 0), like `UIDevice.systemVersion`.
    nonisolated static func systemVersion(_ v: OperatingSystemVersion) -> String {
        v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
