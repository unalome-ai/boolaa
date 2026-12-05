import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import UIKit

/// Invite links (docs/boolaa-spec.md, "Invite links"): `https://boolaa.ro/join/<CODE>`, opened as a universal
/// link (Associated Domains `applinks:boolaa.ro`), plus the custom schemes `boolaa://join/<CODE>` (legacy) and
/// `ro.boolaa.app://join/<CODE>` as fallbacks. CODE is the bubble's invite code; opening a link only shows a
/// preview, joining still needs the members' approval.
enum InviteLink {
    /// Links are always shared with the production host, also from debug builds pointing at a local backend.
    static let host = "boolaa.ro"
    static let acceptedHosts: Set<String> = ["boolaa.ro", "www.boolaa.ro"]
    static let customSchemes: Set<String> = ["boolaa", "ro.boolaa.app"]

    /// The invite code in `url`, normalised, or nil when `url` is not an invite link.
    static func code(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if scheme == "https" {
            guard let host = url.host()?.lowercased(), acceptedHosts.contains(host),
                  parts.count == 2, parts[0].lowercased() == "join" else { return nil }
            return normalize(parts[1])
        }
        if customSchemes.contains(scheme) {
            // boolaa://join/CODE parses as host "join", path "/CODE".
            guard url.host()?.lowercased() == "join", parts.count == 1 else { return nil }
            return normalize(parts[0])
        }
        return nil
    }

    /// Upper-cases and drops spaces and dashes; nil unless 4–32 ASCII letters and digits remain
    /// (the backend's `normalize_invite_code` accepts the same).
    static func normalize(_ raw: String) -> String? {
        let cleaned = (raw.removingPercentEncoding ?? raw).filter { !$0.isWhitespace && $0 != "-" }.uppercased()
        guard (4...32).contains(cleaned.count),
              cleaned.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) }) else { return nil }
        return cleaned
    }

    /// `https://boolaa.ro/join/<CODE>`, plus `?from=<first name>` when `from` (already a first name, see
    /// `firstName(of:)`) is not empty.
    static func url(for code: String, from: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/join/\(normalize(code) ?? code)"
        if let from = sanitizeFrom(from) {
            // Encode everything but the unreserved characters, so `&`, `=`, `+` and `#` survive any parser.
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            components.percentEncodedQuery = "from=" + (from.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }
        return components.url!
    }

    // MARK: Inviter's first name (`?from=`)

    /// At most this many characters of the inviter's name, written and read.
    static let maxFromLength = 30

    /// The sharer's first name for `?from=`: the profile name trimmed, its first whitespace-separated word,
    /// at most 30 characters; nil when empty.
    static func firstName(of profileName: String?) -> String? {
        guard let word = profileName?.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        return sanitizeFrom(String(word))
    }

    /// The `from` label of an opened link, made safe to show: control characters dropped, whitespace
    /// collapsed and trimmed, at most 30 characters; nil when nothing is left. A display label only:
    /// anyone can edit a link, so it is never trusted for anything and always rendered as plain text.
    static func sanitizeFrom(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // Control and format characters (bidi overrides, zero-width spaces) go; whitespace is collapsed below
        // and the zero-width joiner stays so emoji sequences survive.
        let visible = String(String.UnicodeScalarView(raw.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control: scalar.properties.isWhitespace
            case .format: scalar == "\u{200D}"
            default: true
            }
        }))
        let collapsed = visible.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let capped = String(collapsed.prefix(maxFromLength)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? nil : capped
    }

    /// The sanitised `from` query item of an invite link, or nil.
    static func from(_ url: URL) -> String? {
        let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "from" }
        return sanitizeFrom(item?.value)
    }

    /// A crisp QR code for `string`: one point per module times `scale`, no smoothing (show it with
    /// `.interpolation(.none)`).
    static func qrImage(for string: String, scale: CGFloat = 12) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// `get_invite_preview(p_code)`: what a non-member may see before asking to join.
struct InvitePreview: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable {
        /// Already in: `bubbleId` is set so the app can switch to it.
        case member
        /// The caller already asked to join.
        case pending
        /// No free seat.
        case full
        case open
    }

    /// Only set when `status == .member`.
    let bubbleId: UUID?
    let name: String
    let logo: String?
    let memberCount: Int
    let maxSize: Int
    let status: Status

    enum CodingKeys: String, CodingKey {
        case name, logo, status
        case bubbleId = "bubble_id"
        case memberCount = "member_count"
        case maxSize = "max_size"
    }
}
