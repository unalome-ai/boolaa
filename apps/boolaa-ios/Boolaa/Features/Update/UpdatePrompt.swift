import SwiftUI
import UIKit

/// Runs the App Store update check (Core/AppUpdate.swift) and shows its result, like the Android `UpdatePrompt`.
///
/// Called on launch and whenever the scene becomes active; the network calls run at most once an hour and only in
/// release builds (DEBUG: `-UITestUpdate optional|required` fakes a "9.9" result). An optional update is a system
/// alert offered once per version; a required one is a full-screen cover in its own window above everything
/// (sheets, alerts, signed in or out) that can't be dismissed.
@MainActor
final class UpdateCenter {
    static let shared = UpdateCenter()

    private(set) var kind: UpdateKind = .none
    private var lastCheck: Date?
    private var checking = false
    /// The optional version waiting for an active scene to show its alert.
    private var pendingOptional: String?
    private var coverWindow: UIWindow?

    func sceneBecameActive() {
        defer { presentIfNeeded() }
        // Once required, stays required for this run: the installed version can't change under us.
        guard kind != .required, !checking else { return }
        #if DEBUG
        guard lastCheck == nil, let fake = DebugHooks.fakeUpdate else { return }
        lastCheck = .now
        apply(fake)
        #else
        if let lastCheck, Date.now.timeIntervalSince(lastCheck) < AppUpdate.checkInterval { return }
        checking = true
        Task {
            let result = await AppUpdate.check(installed: AppVersion.installed,
                                               dismissed: UserDefaults.standard.string(forKey: AppUpdate.dismissedKey))
            checking = false
            lastCheck = .now
            apply(result)
        }
        #endif
    }

    private func apply(_ result: UpdateKind) {
        kind = result
        if case .optional(let version) = result { pendingOptional = version }
        presentIfNeeded()
    }

    private func presentIfNeeded() {
        guard let scene = Self.activeScene else { return }
        if kind == .required {
            showCover(in: scene)
        } else if let version = pendingOptional, showAlert(version: version, in: scene) {
            pendingOptional = nil
        }
    }

    // MARK: Optional: a system alert

    private func showAlert(version: String, in scene: UIWindowScene) -> Bool {
        guard let top = Self.topViewController(in: scene), !(top is UIAlertController), !top.isBeingDismissed else { return false }
        let alert = UIAlertController(
            title: String(localized: "New version available", comment: "App update alert title"),
            message: String(localized: "Boolaa \(version) is out. Update it from the App Store: your account and data stay.",
                            comment: "App update alert; the argument is the new version number, e.g. 1.2"),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Later", comment: "App update alert: hides this version's offer"),
                                      style: .cancel) { [weak self] _ in
            UserDefaults.standard.set(version, forKey: AppUpdate.dismissedKey)
            self?.kind = .none
        })
        let update = UIAlertAction(title: String(localized: "Update", comment: "Opens the App Store page to update the app"),
                                   style: .default) { [weak self] _ in
            self?.kind = .none
            Self.openStore()
        }
        alert.addAction(update)
        alert.preferredAction = update
        alert.view.accessibilityIdentifier = "update-alert"
        top.present(alert, animated: true)
        return true
    }

    // MARK: Required: a cover in its own window

    private func showCover(in scene: UIWindowScene) {
        guard coverWindow == nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let host = UIHostingController(rootView: UpdateRequiredView().tint(Theme.brandText))
        host.view.backgroundColor = UIColor(Theme.background)
        host.view.accessibilityViewIsModal = true
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.makeKeyAndVisible()
        coverWindow = window
    }

    // MARK: Helpers

    static func openStore() {
        UIApplication.shared.open(AppUpdate.storeURL) { opened in
            if !opened { Task { @MainActor in UIApplication.shared.open(AppUpdate.storeWebURL) } }
        }
    }

    private static var activeScene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    }

    private static func topViewController(in scene: UIWindowScene) -> UIViewController? {
        let window = scene.windows.first { $0.isKeyWindow } ?? scene.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// Blocks the app until it's updated. Calm like the suspended-account screen, no way out but the App Store.
struct UpdateRequiredView: View {
    var body: some View {
        AuthScaffold(title: "Update required", calm: true, screenID: "update-required") {
            Text("This version of Boolaa no longer works. Update the app from the App Store to keep using it.")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { UpdateCenter.openStore() } label: {
                Text("Update", comment: "Opens the App Store page to update the app")
            }
                .buttonStyle(PrimaryButtonStyle(calm: true))
                .accessibilityIdentifier("update-open-store")
        }
        .calmSurface()
        .interactiveDismissDisabled()
    }
}
