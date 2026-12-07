import Foundation
import Testing
@testable import Boolaa

@Suite("App update: version comparison")
struct AppVersionTests {
    @Test(arguments: [
        ("1.10", "1.9", ComparisonResult.orderedDescending),
        ("1.9", "1.10", .orderedAscending),
        ("1.1", "1.1.0", .orderedSame),
        ("1.1.0", "1.1", .orderedSame),
        ("1.2", "1.2.1", .orderedAscending),
        ("2", "1.99.99", .orderedDescending),
        ("1.0", "1", .orderedSame),
        (" 1.2 ", "1.2", .orderedSame),
    ])
    func comparesNumerically(a: String, b: String, expected: ComparisonResult) {
        #expect(AppVersion.compare(a, b) == expected)
    }

    @Test(arguments: ["", "abc", "1..2", "1.2a", "1.-2", ".1", "1."])
    func rejectsInvalidVersions(raw: String) {
        #expect(AppVersion.components(raw) == nil)
        #expect(AppVersion.compare(raw, "1.0") == nil)
        #expect(!AppVersion.isLower(raw, than: "9.9"))
    }

    @Test func installedVersionIsReadable() {
        #expect(AppVersion.isValid(AppVersion.installed))
    }
}

@Suite("App update: decision")
struct AppUpdateKindTests {
    @Test func requiredBelowMinimumRegardlessOfStore() {
        #expect(AppUpdate.kind(installed: "1.0", storeVersion: "1.2", minSupported: "1.1", dismissed: nil) == .required)
        #expect(AppUpdate.kind(installed: "1.0", storeVersion: nil, minSupported: "1.1", dismissed: nil) == .required)
        #expect(AppUpdate.kind(installed: "1.0", storeVersion: "1.2", minSupported: "1.1", dismissed: "1.2") == .required)
        #expect(AppUpdate.kind(installed: "1.9", storeVersion: nil, minSupported: "1.10", dismissed: nil) == .required)
    }

    @Test func optionalWhenStoreIsNewer() {
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.2", minSupported: "1.0", dismissed: nil) == .optional(version: "1.2"))
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.1.1", minSupported: "1.1", dismissed: nil) == .optional(version: "1.1.1"))
    }

    @Test func dismissedVersionStaysHiddenButTheNextOneIsOffered() {
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.2", minSupported: "1.0", dismissed: "1.2") == .none)
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.2", minSupported: "1.0", dismissed: "1.2.0") == .none)
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.3", minSupported: "1.0", dismissed: "1.2") == .optional(version: "1.3"))
    }

    @Test func noneWhenUpToDateOrAhead() {
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.1", minSupported: "1.0", dismissed: nil) == .none)
        #expect(AppUpdate.kind(installed: "1.1.0", storeVersion: "1.1", minSupported: "1.1", dismissed: nil) == .none)
        // TestFlight builds run ahead of the store.
        #expect(AppUpdate.kind(installed: "1.2", storeVersion: "1.1", minSupported: "1.0", dismissed: nil) == .none)
    }

    @Test func failuresNeverBlock() {
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: nil, minSupported: nil, dismissed: nil) == .none)
        // update.json failed: the store offer still works, the required check is skipped.
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: "1.2", minSupported: nil, dismissed: nil) == .optional(version: "1.2"))
        #expect(AppUpdate.kind(installed: "1.1", storeVersion: nil, minSupported: "1.0", dismissed: nil) == .none)
    }

    @Test func checkFallsBackToRomaniaAndSurvivesNetworkErrors() async {
        let lookupFR = AppUpdate.lookupURL(country: "fr"), lookupRO = AppUpdate.lookupURL(country: "ro")
        let fetch: AppUpdate.Fetch = { url in
            switch url {
            case lookupFR: return Data(#"{"resultCount":0,"results":[]}"#.utf8)
            case lookupRO: return Data(#"{"resultCount":1,"results":[{"version":"1.4"}]}"#.utf8)
            default: throw URLError(.notConnectedToInternet)
            }
        }
        #expect(await AppUpdate.fetchStoreVersion(country: "fr", fetch: fetch) == "1.4")
        #expect(await AppUpdate.fetchMinimum(fetch: fetch) == nil)
        let offline: AppUpdate.Fetch = { _ in throw URLError(.notConnectedToInternet) }
        #expect(await AppUpdate.check(installed: "1.0", dismissed: nil, fetch: offline) == .none)
    }

    @Test func urls() {
        let lookup = AppUpdate.lookupURL(country: "ro").absoluteString
        #expect(lookup == "https://itunes.apple.com/lookup?bundleId=ro.boolaa.app&country=ro")
        #expect(AppUpdate.minimumURL(base: URL(string: "https://boolaa.ro")!).absoluteString == "https://boolaa.ro/ios/update.json")
        #expect(AppUpdate.storeURL.absoluteString == "itms-apps://apps.apple.com/app/id6838449182")
    }
}

@Suite("App update: parsing")
struct AppUpdateParsingTests {
    @Test func lookupReadsTheFirstResultsVersion() {
        let body = #"{"resultCount":1,"results":[{"trackId":6838449182,"bundleId":"ro.boolaa.app","version":"1.2.1","trackName":"Boolaa"}]}"#
        #expect(AppUpdate.parseLookup(Data(body.utf8)) == "1.2.1")
    }

    @Test(arguments: [
        #"{"resultCount":0,"results":[]}"#,
        #"{"resultCount":1,"results":[]}"#,
        #"{"resultCount":1,"results":[{"trackId":1}]}"#,
        #"{"resultCount":1,"results":[{"version":"beta"}]}"#,
        #"<html>error</html>"#,
        "",
    ])
    func lookupRejectsEmptyOrBrokenResponses(body: String) {
        #expect(AppUpdate.parseLookup(Data(body.utf8)) == nil)
    }

    @Test func minimumReadsMinSupported() {
        #expect(AppUpdate.parseMinimum(Data(#"{"minSupported":"1.0"}"#.utf8)) == "1.0")
        #expect(AppUpdate.parseMinimum(Data(#"{"minSupported":"1.2.3","note":"x"}"#.utf8)) == "1.2.3")
    }

    @Test(arguments: [#"{}"#, #"{"minSupported":1}"#, #"{"minSupported":""}"#, #"{"minSupported":"soon"}"#, "not json"])
    func minimumRejectsBrokenFiles(body: String) {
        #expect(AppUpdate.parseMinimum(Data(body.utf8)) == nil)
    }
}
