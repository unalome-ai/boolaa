import Foundation

/// What the home-screen widgets show (docs/boolaa-spec.md, "Widgets"). The app writes it into the shared
/// App Group container whenever it loads data, goes to the background or wakes for a background refresh;
/// the widget extension only reads it. The extension never signs in itself: two processes refreshing the
/// same Supabase session would rotate each other's refresh token and sign the user out.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Message: Codable, Equatable, Sendable {
        var sender: String
        var text: String
        var isPhoto: Bool
        var date: Date
    }

    struct Event: Codable, Equatable, Sendable {
        var title: String
        var date: Date
        var location: String?
        var going: Int
    }

    struct Food: Codable, Equatable, Sendable {
        var poster: String
        var text: String?
        var date: Date
        var expiresAt: Date?
        /// File name of the downscaled photo next to the snapshot, nil if it couldn't be downloaded.
        var photoFile: String?
    }

    var signedIn: Bool
    /// The app's display language (per-app language setting), which the extension doesn't inherit.
    var language: String
    var bubbleID: UUID?
    var bubbleName: String?
    /// Unread chat messages in this bubble.
    var unread: Int = 0
    var message: Message?
    /// The next few upcoming events, soonest first, so the widget can move on when one starts.
    var events: [Event] = []
    /// Names of the people waiting for my vote to join.
    var requests: [String] = []
    /// The newest food posts still up for grabs, newest first (the widget skips those that expire).
    var food: [Food] = []
    var updatedAt: Date

    static let signedOut = WidgetSnapshot(signedIn: false, language: "en", updatedAt: .distantPast)

    func upcomingEvents(at now: Date) -> [Event] { events.filter { $0.date >= now } }
    func availableFood(at now: Date) -> [Food] { food.filter { ($0.expiresAt ?? .distantFuture) > now } }
}

/// The four widgets and the screen each opens (`ro.boolaa.app://widget/<kind>?bubble=<id>`).
enum WidgetKind: String, CaseIterable, Sendable {
    case chat, events, requests, food

    static let scheme = "ro.boolaa.app"
    static let host = "widget"

    func link(bubble: UUID?) -> URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = Self.host
        c.path = "/\(rawValue)"
        if let bubble { c.queryItems = [URLQueryItem(name: "bubble", value: bubble.uuidString.lowercased())] }
        return c.url!
    }

    /// nil for anything that isn't a widget link.
    static func parse(_ url: URL) -> (kind: WidgetKind, bubble: UUID?)? {
        guard url.scheme == scheme, url.host() == host,
              let kind = WidgetKind(rawValue: url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else { return nil }
        let bubble = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "bubble" }?.value.flatMap(UUID.init(uuidString:))
        return (kind, bubble)
    }
}

/// Reads and writes the snapshot in the App Group container.
enum WidgetStore {
    static let appGroup = "group.ro.boolaa.app"
    static let snapshotFile = "widget-snapshot.json"

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "Widgets", directoryHint: .isDirectory)
    }

    static func load(from directory: URL? = directory) -> WidgetSnapshot {
        guard let url = directory?.appending(path: snapshotFile), let data = try? Data(contentsOf: url),
              let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data) else { return .signedOut }
        return snapshot
    }

    static func save(_ snapshot: WidgetSnapshot, to directory: URL? = directory) throws {
        guard let directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(snapshot).write(to: directory.appending(path: snapshotFile), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Photos a newer snapshot no longer points at (and everything on sign-out).
    static func removeFiles(except keep: Set<String>, in directory: URL? = directory) {
        guard let directory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path()) else { return }
        for name in names where name != snapshotFile && !keep.contains(name) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
