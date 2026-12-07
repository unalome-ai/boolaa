import Foundation

/// App Store update check, mirroring the Android app's `AppUpdate.kt`: every new store version is offered once
/// ("Later" hides it until the next version); below `minSupported` (boolaa.ro/ios/update.json) the app is blocked
/// until updated. Any network or parse failure means "no update": the check never blocks on errors.
enum UpdateKind: Equatable, Sendable {
    case none
    /// A newer version is on the App Store and the user hasn't dismissed it yet.
    case optional(version: String)
    /// The installed version is below `minSupported`.
    case required
}

/// Dotted version strings ("1.2", "1.2.1") compared numerically by component: "1.10" > "1.9", "1.1" == "1.1.0".
enum AppVersion {
    /// The numeric components, or nil when the string isn't a dotted number (empty, letters, "1..2").
    static func components(_ raw: String) -> [Int]? {
        let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var out: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let n = Int(part), n >= 0 else { return nil }
            out.append(n)
        }
        return out
    }

    static func isValid(_ raw: String) -> Bool { components(raw) != nil }

    /// nil when either side isn't a valid version.
    static func compare(_ a: String, _ b: String) -> ComparisonResult? {
        guard let x = components(a), let y = components(b) else { return nil }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    static func isLower(_ a: String, than b: String) -> Bool { compare(a, b) == .orderedAscending }

    /// CFBundleShortVersionString of the running app.
    static var installed: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
}

enum AppUpdate {
    static let bundleID = "ro.boolaa.app"
    static let appStoreID = "6838449182"
    static let storeURL = URL(string: "itms-apps://apps.apple.com/app/id\(appStoreID)")!
    static let storeWebURL = URL(string: "https://apps.apple.com/app/id\(appStoreID)")!
    static let fallbackCountry = "ro"
    /// The network calls run at most this often; a REQUIRED result stays shown in between.
    static let checkInterval: TimeInterval = 3600
    static let dismissedKey = "appUpdate.dismissedVersion"

    /// `<web base>/ios/update.json`, e.g. https://boolaa.ro/ios/update.json.
    static func minimumURL(base: URL = AppConfig.webBaseURL) -> URL {
        base.appending(path: "ios").appending(path: "update.json")
    }

    static func lookupURL(country: String) -> URL {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [URLQueryItem(name: "bundleId", value: bundleID), URLQueryItem(name: "country", value: country)]
        return c.url!
    }

    /// The device region as an App Store country code ("ro", "fr"), else the fallback.
    static var deviceCountry: String {
        Locale.current.region?.identifier.lowercased().nilIfEmpty ?? fallbackCountry
    }

    // MARK: Parsing

    private struct Lookup: Decodable {
        struct Result: Decodable { let version: String? }
        let resultCount: Int
        let results: [Result]
    }

    private struct Minimum: Decodable { let minSupported: String }

    /// results[0].version of an iTunes lookup response; nil when there's no result or it isn't a version.
    static func parseLookup(_ data: Data) -> String? {
        guard let lookup = try? JSONDecoder().decode(Lookup.self, from: data), lookup.resultCount > 0,
              let version = lookup.results.first?.version?.trimmingCharacters(in: .whitespaces),
              AppVersion.isValid(version) else { return nil }
        return version
    }

    /// `{"minSupported":"1.0"}`; nil when missing or not a version.
    static func parseMinimum(_ data: Data) -> String? {
        guard let minimum = try? JSONDecoder().decode(Minimum.self, from: data) else { return nil }
        let version = minimum.minSupported.trimmingCharacters(in: .whitespaces)
        return AppVersion.isValid(version) ? version : nil
    }

    // MARK: Decision

    /// What to show for `installed`. nil inputs mean that request failed: no minimum skips the required check,
    /// no store version means no optional offer.
    static func kind(installed: String, storeVersion: String?, minSupported: String?, dismissed: String?) -> UpdateKind {
        if let minSupported, AppVersion.isLower(installed, than: minSupported) { return .required }
        guard let storeVersion, AppVersion.isLower(installed, than: storeVersion) else { return .none }
        if let dismissed, AppVersion.compare(dismissed, storeVersion) == .orderedSame { return .none }
        return .optional(version: storeVersion)
    }

    // MARK: Network

    typealias Fetch = @Sendable (URL) async throws -> Data

    static let urlSessionFetch: Fetch = { url in
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// The App Store version for the device's storefront, falling back to the Romanian one when the app isn't
    /// listed there. nil on any failure.
    static func fetchStoreVersion(country: String = deviceCountry, fetch: Fetch = urlSessionFetch) async -> String? {
        if let data = try? await fetch(lookupURL(country: country)), let version = parseLookup(data) { return version }
        guard country != fallbackCountry else { return nil }
        guard let data = try? await fetch(lookupURL(country: fallbackCountry)) else { return nil }
        return parseLookup(data)
    }

    static func fetchMinimum(fetch: Fetch = urlSessionFetch) async -> String? {
        guard let data = try? await fetch(minimumURL()) else { return nil }
        return parseMinimum(data)
    }

    /// Both requests in parallel, then the decision.
    static func check(installed: String, dismissed: String?, fetch: Fetch = urlSessionFetch) async -> UpdateKind {
        async let store = fetchStoreVersion(fetch: fetch)
        async let minimum = fetchMinimum(fetch: fetch)
        let (s, m) = await (store, minimum)
        return kind(installed: installed, storeVersion: s, minSupported: m, dismissed: dismissed)
    }
}
