import SwiftUI
import UIKit

/// Identifiable wrapper so an invite code can drive `.sheet(item:)`.
struct PendingInvite: Identifiable, Hashable {
    let code: String
    /// The inviter's first name from the link's `?from=`, already sanitised (display only).
    var from: String? = nil
    var id: String { code }
}

/// The join preview for an opened invite link (docs/boolaa-spec.md, "Invite links"): name, cover, size and the
/// caller's status. "Request to join" goes through `request_to_join` and the members' vote, like a typed code.
struct JoinInviteSheet: View {
    let code: String
    /// The inviter's first name from the link (`?from=`), sanitised: a plain-text label, never trusted.
    var from: String? = nil
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var busy = false
    @State private var error: String?

    enum Phase: Equatable {
        case loading
        case loaded(InvitePreview)
        case invalid
        case failed(String)
        case sent(InvitePreview)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    content
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("invite-close")
                }
            }
        }
        .task(id: code) { await load() }
        .errorAlert($error)
        // "invite-sheet" is the Home invite sheet (InviteFriendsSheet).
        .accessibilityIdentifier("join-invite-sheet")
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView().padding(.top, 60)
        case .invalid:
            Image(systemName: "link.badge.plus").font(.system(size: 44, weight: .bold)).foregroundStyle(Theme.inkSecondary)
            Text("This invite isn't valid").font(.rounded(.title2, weight: .heavy)).multilineTextAlignment(.center)
                .accessibilityIdentifier("invite-invalid")
            Text("The link may be old or the code was changed. Ask a member for a new one.")
                .font(.subheadline).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
        case .failed(let message):
            Text(verbatim: message).font(.subheadline).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
            Button("Try again") { Task { await load() } }.buttonStyle(SecondaryButtonStyle())
        case .loaded(let preview):
            header(preview)
            actions(preview)
        case .sent(let preview):
            header(preview)
            Label { Text("Request sent") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(Hue.mint.text) }
                .font(.rounded(.headline))
                .accessibilityIdentifier("invite-sent")
            Text("The members vote on your request. You're in once most of them say yes.")
                .font(.subheadline).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
            Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
        }
    }

    private func header(_ preview: InvitePreview) -> some View {
        let hue = Hue.forID(preview.bubbleId) // grape for non-members (no id)
        return VStack(spacing: 12) {
            Text("You've got an invite").font(.rounded(.subheadline, weight: .heavy)).foregroundStyle(Theme.inkSecondary)
                .textCase(.uppercase)
            Group {
                if let logo = preview.logo, !logo.isEmpty {
                    // Private bucket: the preview granted this caller the cover for an hour (get_invite_preview).
                    StoredImage(stored: logo) { phase in
                        if let image = phase.image { image.resizable().scaledToFill().allowsHitTesting(false) } else { BubbleOrb(hue: hue) }
                    }
                    .clipShape(Circle())
                } else {
                    BubbleOrb(hue: hue)
                }
            }
            .frame(width: 96, height: 96)
            .shadow(color: hue.fill.opacity(0.35), radius: 12, y: 6)
            Text(verbatim: preview.name).font(.rounded(.title, weight: .heavy)).multilineTextAlignment(.center)
                .accessibilityIdentifier("invite-name")
            Text("\(preview.memberCount) of \(preview.maxSize) members", comment: "Bubble size: current members of maximum")
                .font(.rounded(.subheadline)).monospacedDigit().foregroundStyle(hue.text)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(hue.wash, in: Capsule())
            if let from = InviteLink.sanitizeFrom(from) {
                // Verbatim: the name comes from the link and is shown as plain text only.
                Text(verbatim: String(localized: "\(from) invited you to join “\(preview.name)”.",
                                      comment: "Invite preview from a link with the inviter's name; arguments: inviter's first name, bubble name"))
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    .accessibilityIdentifier("invite-from")
            }
        }
    }

    @ViewBuilder
    private func actions(_ preview: InvitePreview) -> some View {
        switch preview.status {
        case .open:
            Text("The members vote on your request. You're in once most of them say yes.")
                .font(.subheadline).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
            Button {
                Task { await request(preview) }
            } label: {
                if busy { ProgressView() } else { Text("Request to join") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy)
            .accessibilityIdentifier("invite-request")
        case .pending:
            Label { Text("You've already asked to join. Waiting for the members to approve.") } icon: { Image(systemName: "hourglass") }
                .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                .accessibilityIdentifier("invite-pending")
            Button("Done") { dismiss() }.buttonStyle(SecondaryButtonStyle())
        case .member:
            Text("You're already in this bubble.").font(.subheadline).foregroundStyle(Theme.inkSecondary)
                .accessibilityIdentifier("invite-member")
            Button("Open bubble") {
                if let id = preview.bubbleId { session.selectBubble(id) }
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
        case .full:
            Text(UserFacingError.bubbleFull.message).font(.subheadline).foregroundStyle(Theme.dangerText)
                .accessibilityIdentifier("invite-full")
            Button("Done") { dismiss() }.buttonStyle(SecondaryButtonStyle())
        }
    }

    private func load() async {
        phase = .loading
        do {
            if let preview = try await session.invitePreview(code: code) { phase = .loaded(preview) } else { phase = .invalid }
        } catch {
            phase = .failed(error.userMessage)
        }
    }

    private func request(_ preview: InvitePreview) async {
        busy = true; defer { busy = false }
        do {
            _ = try await session.requestToJoin(code: code)
            phase = .sent(preview)
        } catch {
            switch UserFacingError.classify(error) {
            case .invalidInviteCode: phase = .invalid
            default: self.error = error.userMessage
            }
        }
    }
}

/// Full-screen-ish QR code of a bubble's invite link, for a friend to scan with the Camera app.
struct InviteQRSheet: View {
    let bubbleName: String
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let image = InviteLink.qrImage(for: url.absoluteString) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                        .background(.white, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                        .frame(maxWidth: 300)
                        .accessibilityLabel(Text("QR code"))
                        .accessibilityIdentifier("invite-qr")
                }
                Text("Let a friend scan this to ask to join \(bubbleName).", comment: "Under the invite QR code; the argument is the bubble name")
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
                Text(verbatim: url.absoluteString).font(.footnote.monospaced()).foregroundStyle(Theme.inkSecondary)
                    .textSelection(.enabled)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text("QR code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// A bubble's invite code and link: copy and share both, the link's QR code, and (owner and admins, Settings
/// only) a new code. Shared by Settings and the Home invite sheet. Links carry the sharer's first name
/// (`?from=`); the typed code doesn't change.
struct InviteCard: View {
    let bubble: Bubble
    /// The sharer's first name for `?from=` (`SessionStore.inviterFirstName`).
    var from: String?
    /// The invite sheet shows the link first and the code underneath; Settings the other way round.
    var linkFirst = false
    /// Set in Settings for the owner and admins: shows "New code", which asks before rotating.
    var onRotate: (() -> Void)? = nil
    var rotating = false

    @State private var copied = false
    @State private var linkCopied = false
    @State private var showQR = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var url: URL { InviteLink.url(for: bubble.inviteCode, from: from) }
    /// What both Share buttons send: the link (opens the app or the web page) plus the code to type.
    private var shareText: String {
        String(localized: "Join my bubble “\(bubble.name)” on Boolaa: \(url.absoluteString) (invite code \(bubble.inviteCode))",
               comment: "Share sheet text for the invite (both Share buttons); arguments are the bubble name, the invite link and the invite code")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if linkFirst {
                linkSection
                Divider().padding(.vertical, 2)
                codeSection
            } else {
                codeSection
                Divider().padding(.vertical, 2)
                linkSection
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Hue.grape.wash, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            .strokeBorder(Theme.brandText.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])))
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
        .sensoryFeedback(.success, trigger: linkCopied) { _, now in now }
        .sheet(isPresented: $showQR) {
            InviteQRSheet(bubbleName: bubble.name, url: url).boolaaSheet()
        }
    }

    @ViewBuilder
    private var codeSection: some View {
        Text("Invite code").font(.rounded(.caption, weight: .heavy)).foregroundStyle(Hue.grape.text).textCase(.uppercase)
        HStack(spacing: 10) {
            Text(verbatim: bubble.inviteCode)
                .font(.system(.title, design: .rounded, weight: .heavy))
                .tracking(3)
                .lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(Theme.brandText)
                .accessibilityIdentifier("invite-code")
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = bubble.inviteCode
                copied = true
                A11y.announce(String(localized: "Copied", comment: "VoiceOver announcement after copying the invite code or link"))
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(copied ? Hue.mint.onFill : Hue.grape.text)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(copied ? Hue.mint.fill : Hue.grape.fill.opacity(0.16)))
                    .animation(Motion.bouncy, value: copied)
            }
            .buttonStyle(.squishIcon)
            .accessibilityLabel("Copy invite code")
            .accessibilityIdentifier("invite-copy-code")
            ShareLink(item: shareText) {
                CircleIcon(systemName: "square.and.arrow.up", size: 44, filled: true)
            }
            .buttonStyle(.squishIcon)
            .accessibilityLabel("Share invite code")
        }
    }

    /// The invite link `https://boolaa.ro/join/<CODE>?from=<first name>`: copy, share, QR code.
    @ViewBuilder
    private var linkSection: some View {
        let url = url
        Text("Invite link").font(.rounded(.caption, weight: .heavy)).foregroundStyle(Hue.grape.text).textCase(.uppercase)
        Text(verbatim: url.absoluteString)
            .font(.footnote.monospaced()).foregroundStyle(Theme.brandText)
            .lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled)
            // Read as "Invite link, boolaa.ro/join/CODE" rather than the raw URL spelled out.
            .accessibilityLabel(Text("Invite link"))
            .accessibilityValue(Text(verbatim: url.host().map { "\($0)\(url.path())" } ?? url.absoluteString))
            .accessibilityIdentifier("invite-link")
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
            Button {
                UIPasteboard.general.url = url
                linkCopied = true
                A11y.announce(String(localized: "Copied", comment: "VoiceOver announcement after copying the invite code or link"))
                Task { try? await Task.sleep(for: .seconds(1.5)); linkCopied = false }
            } label: {
                Label("Copy link", systemImage: linkCopied ? "checkmark" : "link")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("invite-copy-link")
            ShareLink(item: shareText) {
                Label("Share link", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("invite-share-link")
            Button { showQR = true } label: {
                Label("QR code", systemImage: "qrcode").frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("invite-qr-button")
            if let onRotate {
                Button(action: onRotate) {
                    Label("New code", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                }
                .disabled(rotating)
                .accessibilityIdentifier("invite-rotate")
            }
        }
        .font(.rounded(.subheadline, weight: .bold))
        .lineLimit(2)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(Hue.grape.text)
    }
}

/// "Invite friends" from Home (docs/boolaa-spec.md): the current bubble's link and code with Share, Copy and
/// the QR code. Opens once on its own right after creating a bubble. Rotating the code stays in Settings.
struct InviteFriendsSheet: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let bubble = session.currentBubble {
                        Text("Anyone with this link or code can ask to join. Members approve each request.",
                             comment: "Invite sheet body")
                            .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                        InviteCard(bubble: bubble, from: session.inviterFirstName, linkFirst: true)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(Text("Invite friends", comment: "Invite sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("invite-sheet-done")
                }
            }
        }
        .accessibilityIdentifier("invite-sheet")
    }
}
