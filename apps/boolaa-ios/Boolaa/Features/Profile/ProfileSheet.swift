import SwiftUI

/// Avatar, name, email, safety, legal and account actions (spec §12, Safety and account).
struct ProfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var name = ""
    @State private var busy = false
    @State private var showPicker = false
    @State private var error: String?
    @State private var path: [ProfileDestination] = []
    @State private var legalPage: LegalPage?
    @State private var showDeleteAccount = false
    @State private var showExportData = false
    @State private var showFeedback = false
    /// Set by the feedback sheet on success; the thanks notice shows once the sheet has closed.
    @State private var feedbackSent = false
    @State private var notice: String?

    enum ProfileDestination: Hashable { case blocked, security, notifications }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 20) {
                    if let notice {
                        Text(verbatim: notice)
                            .font(.rounded(.subheadline, weight: .bold)).foregroundStyle(Hue.mint.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Hue.mint.wash, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .transition(.opacity)
                            .accessibilityIdentifier("profile-notice")
                    }
                    avatarPicker
                    .accessibilityIdentifier("avatar-picker")
                    .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Name").font(.rounded(.caption)).foregroundStyle(Theme.inkSecondary).padding(.leading, 4)
                        TextField("Your name", text: $name).boolaaField().accessibilityIdentifier("profile-name")
                        Text("Email").font(.rounded(.caption)).foregroundStyle(Theme.inkSecondary).padding(.top, 6).padding(.leading, 4)
                        Text(verbatim: session.email ?? "").foregroundStyle(Theme.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading).boolaaField()
                    }

                    Button("Save") {
                        Task {
                            busy = true; defer { busy = false }
                            do { try await session.updateProfile(name: name.trimmingCharacters(in: .whitespaces)) }
                            catch { self.error = error.userMessage }
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty || name == session.profile?.name)

                    VStack(spacing: 10) {
                        NavigationLink(value: ProfileDestination.security) {
                            ProfileRow(title: "Sign-in & security", icon: "lock.fill", trailing: "chevron.right", hue: .indigo)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("security-row")
                        NavigationLink(value: ProfileDestination.notifications) {
                            ProfileRow(title: LocalizedStringResource("Notifications", comment: "Screen title"),
                                       icon: "bell.fill", trailing: "chevron.right", hue: .grape)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("notifications-row")
                        LanguageRow()
                        NavigationLink(value: ProfileDestination.blocked) {
                            ProfileRow(title: "Blocked users", icon: "hand.raised.fill", trailing: "chevron.right", hue: .coral)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("blocked-users-row")
                        Button { legalPage = .privacy } label: {
                            ProfileRow(title: LegalPage.privacy.title, icon: "lock.shield.fill", trailing: "arrow.up.forward", hue: .mint)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("privacy-row")
                        Button { legalPage = .terms } label: {
                            ProfileRow(title: LegalPage.terms.title, icon: "doc.text.fill", trailing: "arrow.up.forward", hue: .sunny)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("terms-row")
                        Button { showFeedback = true } label: {
                            ProfileRow(title: LocalizedStringResource("Send feedback", comment: "Profile row and sheet title"),
                                       subtitle: LocalizedStringResource("Report a problem or suggest an improvement",
                                                                         comment: "Subtitle of the Send feedback row"),
                                       icon: "bubble.left.and.exclamationmark.bubble.right.fill", trailing: "chevron.right", hue: .pink)
                        }
                        .buttonStyle(.squish)
                        .accessibilityIdentifier("settings-feedback")
                    }

                    Button("Sign out") {
                        Task { dismiss(); await session.signOut() }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("sign-out")

                    Button { showExportData = true } label: {
                        Label { Text("Download my data") } icon: { Image(systemName: "arrow.down.doc") }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.brandText)
                            .frame(minHeight: 44)
                    }
                    .padding(.top, 4)
                    .accessibilityIdentifier("export-data")

                    Button(role: .destructive) { showDeleteAccount = true } label: {
                        Label { Text("Delete account") } icon: { Image(systemName: "trash") }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.dangerText)
                            .frame(minHeight: 44)
                    }
                    .padding(.top, 4)
                    .accessibilityIdentifier("delete-account")
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: ProfileDestination.self) { destination in
                switch destination {
                case .blocked: BlockedUsersView().calmSurface()
                case .security: SecurityView()
                case .notifications: NotificationsView()
                }
            }
            .legalPageSheet($legalPage)
            .sheet(isPresented: $showExportData) {
                ExportDataSheet().boolaaSheet()
            }
            .sheet(isPresented: $showFeedback, onDismiss: {
                guard feedbackSent else { return }
                feedbackSent = false
                show(String(localized: "Thanks! We read every message.", comment: "Notice after sending feedback"))
            }) {
                FeedbackSheet(onSent: { feedbackSent = true }).boolaaSheet()
            }
            .sheet(isPresented: $showDeleteAccount) {
                DeleteAccountSheet(onDeleted: { showDeleteAccount = false; dismiss() }).calmSurface().boolaaSheet()
            }
            .onAppear {
                name = session.profile?.name ?? ""
                switch DebugHooks.consumeProfileOpen() {
                case "blocked": path = [.blocked]
                case "security": path = [.security]
                case "notifications": path = [.notifications]
                case "deleteAccount": showDeleteAccount = true
                case "exportData": showExportData = true
                case "feedback": showFeedback = true
                default: break
                }
            }
            .errorAlert($error)
        }
    }

    private func show(_ text: String) {
        withAnimation(Motion.gentle) { notice = text }
        A11y.announce(text)
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == text { withAnimation(Motion.gentle) { notice = nil } }
        }
    }

    private var avatarPicker: some View {
        Button { showPicker = true } label: { avatarLabel }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Change profile photo", comment: "Accessibility label of the avatar button in the profile sheet"))
            .accessibilityAddTraits(.isButton)
            .photoSourcePicker(isPresented: $showPicker, cameraDevice: .front) { picked in Task { await uploadAvatar(picked) } }
    }

    // Built here (main actor), outside the Button closure.
    private var avatarLabel: some View {
        ZStack(alignment: .bottomTrailing) {
            AvatarView(user: session.profile, size: 112)
                .padding(5)
                .background(Circle().strokeBorder(
                    AngularGradient(colors: [Hue.grape.fill, Hue.pink.fill, Hue.sunny.fill, Hue.mint.fill, Hue.sky.fill, Hue.grape.fill], center: .center),
                    lineWidth: 3))
            Image(systemName: "camera.fill").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                .frame(width: 38, height: 38).background(Circle().fill(Hue.grape.gradient))
                .overlay(Circle().strokeBorder(Theme.background, lineWidth: 3))
        }
        .overlay { if busy { ProgressView() } }
    }

    private func uploadAvatar(_ picked: PickedPhoto) async {
        guard let me = session.userID else { return }
        busy = true; defer { busy = false }
        do {
            let raw = try await picked.data()
            let jpeg = try await Task.detached(priority: .userInitiated) {
                try ImageCompression.jpeg(from: raw, for: .avatars)
            }.value
            let url = try await session.api.uploadImage(jpeg, bucket: .avatars, userID: me)
            try await session.updateProfile(avatar: url)
        } catch { self.error = error.userMessage }
    }
}

/// A tappable row styled like the other profile fields.
struct ProfileRow: View {
    var title: LocalizedStringResource
    var subtitle: LocalizedStringResource? = nil
    var icon: String
    var trailing: String
    var hue: Hue = .grape

    var body: some View {
        HStack(spacing: 12) {
            FeatureBadge(icon: icon, hue: hue, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(Theme.inkSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, subtitle == nil ? 0 : 8)
            Spacer()
            Image(systemName: trailing).font(.subheadline.weight(.bold)).foregroundStyle(Theme.inkSecondary)
        }
        .font(.body.weight(.medium))
        .padding(.horizontal, 12)
        .frame(minHeight: 56)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Shows the app's current language in its own language; tapping opens the app's page in Settings,
/// where iOS offers the per-app language picker. There is deliberately no in-app override.
struct LanguageRow: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            HStack(spacing: 12) {
                FeatureBadge(icon: "globe", hue: .sky, size: 34)
                Text("Language").foregroundStyle(.primary)
                Spacer()
                Text(verbatim: AppLanguage.current.nativeName).foregroundStyle(Theme.inkSecondary)
                Image(systemName: "arrow.up.forward").font(.subheadline.weight(.bold)).foregroundStyle(Theme.inkSecondary)
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 12)
            .frame(minHeight: 56)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.squish)
        .accessibilityHint(Text("Opens Settings, where you can choose the app language."))
        .accessibilityIdentifier("language-row")
    }
}
