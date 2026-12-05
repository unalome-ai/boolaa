import SwiftUI
import WidgetKit

/// Home-screen widgets (docs/boolaa-spec.md, "Widgets"): Chat, Next event, Join requests and Food Circle,
/// small and medium, for the bubble selected in the app. They read the snapshot the app writes.
@main
struct BoolaaWidgetBundle: WidgetBundle {
    var body: some Widget {
        ChatWidget()
        EventWidget()
        RequestsWidget()
        FoodWidget()
        OverviewWidget()
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .preview) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let stored = WidgetStore.load()
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview && stored.bubbleID == nil ? .preview : stored))
    }

    /// One entry now, then one at each moment the content changes on its own (an event starts, food expires).
    /// The app reloads the timelines whenever it writes a new snapshot.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetStore.load()
        let now = Date.now
        let horizon = now.addingTimeInterval(6 * 3600)
        let changes = (snapshot.events.map(\.date) + snapshot.food.compactMap(\.expiresAt))
            .filter { $0 > now && $0 < horizon }
        let entries = ([now] + Set(changes).sorted()).map { SnapshotEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
    }
}

struct ChatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BoolaaChat", provider: SnapshotProvider()) { ChatWidgetView(entry: $0) }
            .configurationDisplayName(Text("Chat", comment: "Widget name"))
            .description(Text("The newest message in your bubble and how many you haven't read.", comment: "Widget gallery description"))
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct EventWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BoolaaNextEvent", provider: SnapshotProvider()) { EventWidgetView(entry: $0) }
            .configurationDisplayName(Text("Next event", comment: "Widget name"))
            .description(Text("Your bubble's next event.", comment: "Widget gallery description"))
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct RequestsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BoolaaJoinRequests", provider: SnapshotProvider()) { RequestsWidgetView(entry: $0) }
            .configurationDisplayName(Text("Join requests", comment: "Widget name"))
            .description(Text("People waiting for your approval to join.", comment: "Widget gallery description"))
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct FoodWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BoolaaFoodCircle", provider: SnapshotProvider()) { FoodWidgetView(entry: $0) }
            .configurationDisplayName(Text("Food Circle", comment: "Widget name"))
            .description(Text("The newest food shared in your bubble.", comment: "Widget gallery description"))
            .supportedFamilies([.systemSmall, .systemMedium])
            .contentMarginsDisabled()
    }
}

struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BoolaaOverview", provider: SnapshotProvider()) { OverviewWidgetView(entry: $0) }
            .configurationDisplayName(Text("Your bubble", comment: "Widget name: the large widget with all features"))
            .description(Text("Chat, the next event, join requests and food from your bubble at a glance.", comment: "Widget gallery description"))
            .supportedFamilies([.systemLarge])
    }
}

extension WidgetSnapshot {
    /// The widget gallery's sample before the app has written anything.
    static let preview: WidgetSnapshot = {
        let now = Date.now
        return WidgetSnapshot(
            signedIn: true, language: AppLanguage.resolve(Bundle.main.preferredLocalizations).rawValue,
            bubbleID: UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001"), bubbleName: "Flatmates", unread: 3,
            message: .init(sender: "Bob", text: "Pizza tonight? 🍕", isPhoto: false, date: now.addingTimeInterval(-600)),
            events: [.init(title: "Movie night", date: now.addingTimeInterval(26 * 3600), location: "Living room", going: 4)],
            requests: ["Carol"],
            food: [.init(poster: "Alice", text: "Banana bread, help yourself", date: now.addingTimeInterval(-3600), expiresAt: nil, photoFile: nil)],
            updatedAt: now)
    }()
}
