import GoogleSignIn
import SwiftUI

@main
struct BoolaaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: SessionStore
    @State private var safety: SafetyStore
    @State private var unread: UnreadStore

    init() {
        let device = DeviceIdentity.load(label: DeviceIdentity.currentLabel, override: DebugHooks.deviceIDOverride)
        let session = SessionStore(api: BoolaaAPI(client: Backend.shared), device: device)
        _session = State(initialValue: session)
        _safety = State(initialValue: SafetyStore(session: session))
        _unread = State(initialValue: UnreadStore(session: session))
        PushCenter.shared.session = session
        WidgetSync.shared.session = session
        // Pull to refresh: the platform indicator tinted grape (design-system.md §8.3).
        UIRefreshControl.appearance().tintColor = UIColor(Hue.grape.fill)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(safety)
                .environment(unread)
                .environment(PushCenter.shared)
                .environment(Connectivity.shared)
                .tint(Theme.brandText)
                .task {
                    // App Store update check (launch); also on every return to the front below.
                    UpdateCenter.shared.sceneBecameActive()
                    session.start()
                    await DebugHooks.applyAutoLogin(session: session)
                }
                // Push token: registered on every start and sign-in once the gate is open, re-checked when the
                // app comes back (the user may have allowed notifications in iOS Settings meanwhile).
                .task(id: "\(session.userID?.uuidString ?? "")|\(session.route == .main || session.route == .onboarding)") {
                    await PushCenter.shared.sessionBecameReady()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await PushCenter.shared.sessionBecameReady() } }
                    // Back from the background: visible screens refetch and resubscribe (Connectivity).
                    if phase == .background {
                        Connectivity.shared.appDidEnterBackground()
                        WidgetSync.shared.appDidEnterBackground()
                    }
                    if phase == .active {
                        Connectivity.shared.appBecameActive()
                        UpdateCenter.shared.sceneBecameActive()
                    }
                }
                // Back online (or foreground): re-run the device check if the app started from its cached view,
                // reload the bubbles list and send the chat messages written offline.
                .onChange(of: Connectivity.shared.refreshGeneration) { _, _ in
                    Task {
                        await session.reconnected()
                        if Connectivity.shared.status == .online { await ChatOutbox.shared.flush() }
                    }
                }
                .onOpenURL { url in
                    // Google Sign-In's redirect, an invite link (boolaa://join/…, ro.boolaa.app://join/…, or a
                    // universal link delivered as a URL), else an OAuth / email-link callback (ro.boolaa.app://auth/callback).
                    // A widget tap: ro.boolaa.app://widget/<kind>?bubble=<id> (same scheme as the auth callback).
                    if let link = WidgetKind.parse(url) { PushCenter.shared.openWidget(link.kind, bubble: link.bubble); return }
                    if GIDSignIn.sharedInstance.handle(url) { return }
                    if session.handleInviteURL(url) { return }
                    guard url.scheme == AppConfig.authCallbackURL.scheme else { return }
                    Task { await session.handleAuthCallback(url, expectingRecovery: PasswordResetFlow.isWaitingForCode) }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    // Universal link https://boolaa.ro/join/<CODE> (Associated Domains applinks:boolaa.ro).
                    if let url = activity.webpageURL { session.handleInviteURL(url) }
                }
        }
    }
}
