import BackgroundTasks
import Foundation
import UIKit
import WidgetKit

/// Keeps the home-screen widgets' snapshot (Shared/WidgetSnapshot.swift) current for the selected bubble:
/// after the app loads, when it goes to the background, on a push in the foreground, on bubble and unread
/// changes, and from a background app refresh about every 30 minutes (iOS decides when).
@MainActor
final class WidgetSync {
    static let shared = WidgetSync()
    nonisolated static let refreshTaskID = "ro.boolaa.app.widget-refresh"

    weak var session: SessionStore?
    private let reloads = ReloadCoalescer()
    private var last: WidgetSnapshot?
    /// Bumped on sign-out so a refresh still in flight can't write the previous account's data back.
    private var generation = 0

    func scheduleRefresh() {
        reloads.schedule(after: .seconds(1)) { [weak self] in await self?.refresh() }
    }

    /// Fetches the selected bubble's newest message, next events, waiting requests and food, then writes the
    /// snapshot and reloads the widgets if anything changed. A failed fetch keeps the previous snapshot.
    func refresh() async {
        guard let session else { return }
        let mine = generation
        let api = session.api
        guard let userID = try? await api.client.auth.session.user.id, mine == generation else { return }
        let previous = last ?? WidgetStore.load()
        // In a background launch the bubble list may not be loaded yet: fall back to the stored selection.
        guard let bubbleID = session.currentBubble?.id ?? session.currentBubbleID ?? previous.bubbleID else {
            if session.memberships?.isEmpty == true { await write(WidgetSnapshot(signedIn: true, language: AppLanguage.current.rawValue, updatedAt: .now), generation: mine) }
            return
        }
        let name = session.bubbles.first { $0.id == bubbleID }?.name ?? (previous.bubbleID == bubbleID ? previous.bubbleName : nil)
        do {
            async let messages = api.chatMessages(bubbleID: bubbleID, limit: 1, includeDeleted: false)
            async let events = api.upcomingEvents(bubbleID: bubbleID, limit: 3)
            async let requests = api.joinRequests(bubbleID: bubbleID)
            async let food = api.foodPosts(bubbleID: bubbleID, limit: 5)
            async let unread = api.chatUnreadCounts()
            let visibleFood = try await food.filter { $0.isVisible(at: .now) }.prefix(2)
            var snapshot = try await WidgetSnapshot(
                signedIn: true,
                language: AppLanguage.current.rawValue,
                bubbleID: bubbleID,
                bubbleName: name,
                unread: unread.first { $0.bubbleId == bubbleID }?.unreadCount ?? 0,
                message: messages.last.map {
                    .init(sender: $0.sender?.displayName ?? String(localized: "Someone"), text: $0.previewText,
                          isPhoto: $0.imagePath != nil && $0.content.isEmpty, date: $0.createdAt)
                },
                events: events.map { .init(title: $0.title, date: $0.datetime, location: $0.location, going: $0.rsvpList.count) },
                requests: requests.filter { !$0.approverIds.contains(userID) }
                    .map { $0.user?.displayName ?? String(localized: "Someone") },
                food: visibleFood.map {
                    .init(poster: $0.user?.displayName ?? String(localized: "Someone"), text: $0.description,
                          date: $0.createdAt, expiresAt: $0.expiresAt, photoFile: nil)
                },
                updatedAt: .now)
            guard mine == generation else { return }
            for (index, post) in visibleFood.enumerated() {
                snapshot.food[index].photoFile = await photo(for: post, reusing: previous)
            }
            await write(snapshot, generation: mine)
        } catch {
            return
        }
    }

    /// Sign-out and account deletion: the widgets fall back to "Open Boolaa to sign in" and nothing stays behind.
    func signedOut() {
        generation += 1
        reloads.cancel()
        last = .signedOut
        try? WidgetStore.save(.signedOut)
        WidgetStore.removeFiles(except: [])
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func write(_ snapshot: WidgetSnapshot, generation mine: Int) async {
        guard mine == generation else { return }
        var compare = snapshot, previous = last ?? WidgetStore.load()
        compare.updatedAt = .distantPast; previous.updatedAt = .distantPast
        last = snapshot
        guard compare != previous else { return }
        try? WidgetStore.save(snapshot)
        WidgetStore.removeFiles(except: Set(snapshot.food.compactMap(\.photoFile)))
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// A small JPEG of the post's photo in the shared container (widgets can't fetch signed URLs themselves).
    private func photo(for post: FoodPost, reusing previous: WidgetSnapshot) async -> String? {
        let file = "food-\(post.id.uuidString.lowercased()).jpg"
        if previous.food.contains(where: { $0.photoFile == file }),
           let dir = WidgetStore.directory, FileManager.default.fileExists(atPath: dir.appending(path: file).path()) { return file }
        guard let dir = WidgetStore.directory, let url = await PhotoURLs.shared.resolve(post.image),
              let (data, _) = try? await Backend.session.data(from: url),
              let jpeg = await Self.thumbnail(data, maxSide: 360) else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try jpeg.write(to: dir.appending(path: file), options: .atomic)
            return file
        } catch { return nil }
    }

    nonisolated private static func thumbnail(_ data: Data, maxSide: CGFloat) async -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Leaving the app: one last refresh (with the few seconds iOS grants) and the next background refresh.
    func appDidEnterBackground() {
        scheduleBackgroundRefresh()
        reloads.cancel()
        var taskID = UIBackgroundTaskIdentifier.invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "widget-refresh") { UIApplication.shared.endBackgroundTask(taskID) }
        Task {
            await refresh()
            UIApplication.shared.endBackgroundTask(taskID)
        }
    }

    // MARK: Background refresh

    /// Called once from `didFinishLaunching` (before it returns, as BGTaskScheduler requires).
    func registerBackgroundRefresh() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskID, using: .main) { task in
            MainActor.assumeIsolated { WidgetSync.shared.handle(task) }
        }
    }

    func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func handle(_ task: BGTask) {
        scheduleBackgroundRefresh()
        let work = Task { await refresh() }
        task.expirationHandler = { work.cancel() }
        Task {
            await work.value
            task.setTaskCompleted(success: !work.isCancelled)
        }
    }
}
