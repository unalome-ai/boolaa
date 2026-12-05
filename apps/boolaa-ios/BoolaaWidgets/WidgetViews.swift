import SwiftUI
import WidgetKit

// MARK: Shared pieces

/// Every widget: the app's language (the extension doesn't inherit the per-app language), the card
/// background with a wash of the feature's colour, the tap link, and the signed-out / no-bubble state.
private struct WidgetFrame<Content: View>: View {
    let entry: SnapshotEntry
    let kind: WidgetKind
    let hue: Hue
    /// Food Circle turns the system margins off (its small size is a full-bleed photo) and pads itself.
    var marginsDisabled = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        Group {
            if entry.snapshot.signedIn, entry.snapshot.bubbleID != nil {
                content()
            } else {
                SignedOutView(hue: hue).padding(marginsDisabled ? 16 : 0)
            }
        }
        .environment(\.locale, Locale(identifier: entry.snapshot.language))
        .containerBackground(for: .widget) {
            ZStack {
                Theme.card
                LinearGradient(colors: [hue.wash, .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .widgetURL(kind.link(bubble: entry.snapshot.bubbleID))
    }
}

private struct SignedOutView: View {
    let hue: Hue
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "person.crop.circle.badge.questionmark").font(.title2).foregroundStyle(hue.text)
            Spacer(minLength: 0)
            Text("Open Boolaa to sign in", comment: "Widget shown when signed out or without a bubble")
                .font(.rounded(.subheadline)).foregroundStyle(Theme.ink).lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Icon, feature name and (medium) the bubble name; an optional count badge on the right.
private struct Header: View {
    let icon: String
    let title: Text
    let hue: Hue
    let bubble: String?
    var count = 0
    @Environment(\.widgetFamily) private var family

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(hue.onFill)
                .frame(width: 24, height: 24).background(Circle().fill(hue.gradient))
            VStack(alignment: .leading, spacing: 0) {
                title.font(.rounded(.caption)).foregroundStyle(hue.text).lineLimit(1)
                if family != .systemSmall, let bubble {
                    Text(verbatim: bubble).font(.caption2).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if count > 0 {
                Text(verbatim: count > 99 ? "99+" : "\(count)")
                    .font(.rounded(.caption2)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.danger))
            }
        }
    }
}

private struct EmptyLine: View {
    let text: Text
    var body: some View {
        text.font(.rounded(.subheadline)).foregroundStyle(Theme.inkSecondary).lineLimit(2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// "14:05" today, "Tue" this week, "3 Dec" before that.
private struct ShortDate: View {
    let date: Date
    var body: some View {
        Group {
            if Calendar.current.isDateInToday(date) {
                Text(date, format: .dateTime.hour().minute())
            } else if date > Date.now.addingTimeInterval(-6 * 86_400) {
                Text(date, format: .dateTime.weekday(.abbreviated))
            } else {
                Text(date, format: .dateTime.day().month(.abbreviated))
            }
        }
        .font(.caption2).foregroundStyle(Theme.inkSecondary)
    }
}

private struct Initial: View {
    let name: String
    let size: CGFloat
    var body: some View {
        let hue = Hue.forSeed(name)
        Text(verbatim: String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .bold, design: .rounded)).foregroundStyle(hue.onFill)
            .frame(width: size, height: size).background(Circle().fill(hue.gradient))
            .overlay(Circle().stroke(Theme.card, lineWidth: 2))
    }
}

// MARK: Chat

struct ChatWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.snapshot
        WidgetFrame(entry: entry, kind: .chat, hue: Feature.chat.hue) {
            VStack(alignment: .leading, spacing: 6) {
                Header(icon: Feature.chat.icon, title: Text("Chat", comment: "Widget name"), hue: Feature.chat.hue, bubble: s.bubbleName, count: s.unread)
                if let m = s.message {
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: m.sender).font(.rounded(.subheadline)).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: 4)
                        ShortDate(date: m.date)
                    }
                    Group {
                        if m.isPhoto {
                            Label { Text("Photo", comment: "Chat message that is only a photo") } icon: { Image(systemName: "photo") }
                        } else {
                            Text(verbatim: m.text)
                        }
                    }
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    .lineLimit(family == .systemSmall ? 3 : 2)
                    .privacySensitive()
                } else {
                    EmptyLine(text: Text("Say hi!", comment: "Chat widget without messages"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Next event

struct EventWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.snapshot
        let hue = Feature.events.hue
        WidgetFrame(entry: entry, kind: .events, hue: hue) {
            VStack(alignment: .leading, spacing: 6) {
                Header(icon: Feature.events.icon, title: Text("Next event", comment: "Widget name"), hue: hue, bubble: s.bubbleName)
                if let e = s.upcomingEvents(at: entry.date).first {
                    Spacer(minLength: 0)
                    Text(e.date, format: .dateTime.weekday(.wide).day().month(.abbreviated))
                        .font(.rounded(.caption)).foregroundStyle(hue.text).lineLimit(1)
                    Text(verbatim: e.title).font(.rounded(family == .systemSmall ? .subheadline : .headline))
                        .foregroundStyle(Theme.ink).lineLimit(2)
                    HStack(spacing: 8) {
                        Label { Text(e.date, format: .dateTime.hour().minute()) } icon: { Image(systemName: "clock") }
                        if family != .systemSmall, let place = e.location, !place.isEmpty {
                            Label { Text(verbatim: place) } icon: { Image(systemName: "mappin") }.lineLimit(1)
                        }
                    }
                    .font(.caption2).foregroundStyle(Theme.inkSecondary).labelStyle(.titleAndIcon)
                } else {
                    EmptyLine(text: Text("Nothing planned yet", comment: "Next event widget without upcoming events"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Join requests

struct RequestsWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.snapshot
        let hue = Hue.mint
        WidgetFrame(entry: entry, kind: .requests, hue: hue) {
            VStack(alignment: .leading, spacing: 6) {
                Header(icon: "person.badge.plus", title: Text("Join requests", comment: "Widget name"), hue: hue, bubble: s.bubbleName)
                Spacer(minLength: 0)
                if s.requests.isEmpty {
                    EmptyLine(text: Text("Nobody is waiting", comment: "Join requests widget when no request needs your vote"))
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        Text(verbatim: "\(s.requests.count)").font(.system(size: 40, weight: .heavy, design: .rounded))
                            .foregroundStyle(hue.text).monospacedDigit()
                        HStack(spacing: -8) {
                            ForEach(Array(s.requests.prefix(family == .systemSmall ? 2 : 4).enumerated()), id: \.offset) { _, name in
                                Initial(name: name, size: 28)
                            }
                        }
                    }
                    Text("Waiting for your approval", comment: "Home section and widget: join requests that need your vote")
                        .font(.rounded(.caption)).foregroundStyle(Theme.ink).lineLimit(2)
                    if family != .systemSmall {
                        Text(verbatim: s.requests.prefix(3).joined(separator: ", "))
                            .font(.caption2).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Food Circle

struct FoodWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let s = entry.snapshot
        let hue = Feature.food.hue
        let post = s.availableFood(at: entry.date).first
        WidgetFrame(entry: entry, kind: .food, hue: hue, marginsDisabled: true) {
            if let post {
                if family == .systemSmall {
                    ZStack(alignment: .bottomLeading) {
                        photo(post, hue: hue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: post.poster).font(.rounded(.caption)).foregroundStyle(.white).lineLimit(1)
                            if let text = post.text, !text.isEmpty {
                                Text(verbatim: text).font(.caption2).foregroundStyle(.white.opacity(0.9)).lineLimit(2)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                    }
                } else {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Header(icon: Feature.food.icon, title: Text("Food Circle", comment: "Widget name"), hue: hue, bubble: s.bubbleName)
                            Spacer(minLength: 0)
                            Text(verbatim: post.poster).font(.rounded(.subheadline)).foregroundStyle(Theme.ink).lineLimit(1)
                            if let text = post.text, !text.isEmpty {
                                Text(verbatim: text).font(.subheadline).foregroundStyle(Theme.inkSecondary).lineLimit(2)
                            }
                            ShortDate(date: post.date)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        photo(post, hue: hue)
                            .frame(width: 118)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
                    }
                    .padding(16)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Header(icon: Feature.food.icon, title: Text("Food Circle", comment: "Widget name"), hue: hue, bubble: s.bubbleName)
                    EmptyLine(text: Text("Empty table", comment: "Food Circle widget when nothing is up for grabs"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
            }
        }
    }

    private func photo(_ post: WidgetSnapshot.Food, hue: Hue) -> some View {
        Group {
            if let file = post.photoFile, let url = WidgetStore.directory?.appending(path: file),
               let image = UIImage(contentsOfFile: url.path()) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    hue.gradient
                    Image(systemName: Feature.food.icon).font(.title).foregroundStyle(hue.onFill)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: Your bubble (large: all four at a glance)

/// Widgets can't scroll, so the large one stacks the four features; each row opens its own screen.
struct OverviewWidgetView: View {
    let entry: SnapshotEntry

    var body: some View {
        let s = entry.snapshot
        let bubbleHue = Hue.forID(s.bubbleID)
        WidgetFrame(entry: entry, kind: .chat, hue: bubbleHue) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(bubbleHue.gradient).frame(width: 14, height: 14)
                    Text(verbatim: s.bubbleName ?? "Boolaa").font(.rounded(.headline)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                }
                row(.chat, icon: Feature.chat.icon, hue: Feature.chat.hue, title: Text("Chat", comment: "Widget name"), count: s.unread) {
                    if let m = s.message {
                        Text(verbatim: m.sender).font(.rounded(.caption)).foregroundStyle(Theme.ink)
                        + Text(verbatim: "  ")
                        + (m.isPhoto ? Text("Photo", comment: "Chat message that is only a photo") : Text(verbatim: m.text))
                            .font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("Say hi!", comment: "Chat widget without messages").font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                }
                .privacySensitive()
                row(.events, icon: Feature.events.icon, hue: Feature.events.hue, title: Text("Next event", comment: "Widget name")) {
                    if let e = s.upcomingEvents(at: entry.date).first {
                        Text(verbatim: e.title).font(.rounded(.caption)).foregroundStyle(Theme.ink)
                        + Text(verbatim: "  ")
                        + Text(e.date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                            .font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("Nothing planned yet", comment: "Next event widget without upcoming events").font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                }
                row(.requests, icon: "person.badge.plus", hue: .mint, title: Text("Join requests", comment: "Widget name"), count: s.requests.count) {
                    if s.requests.isEmpty {
                        Text("Nobody is waiting", comment: "Join requests widget when no request needs your vote").font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text(verbatim: s.requests.prefix(3).joined(separator: ", ")).font(.rounded(.caption)).foregroundStyle(Theme.ink)
                        + Text(verbatim: "  ")
                        + Text("Waiting for your approval", comment: "Home section and widget: join requests that need your vote")
                            .font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                }
                row(.food, icon: Feature.food.icon, hue: Feature.food.hue, title: Text("Food Circle", comment: "Widget name"),
                    thumbnail: s.availableFood(at: entry.date).first?.photoFile) {
                    if let f = s.availableFood(at: entry.date).first {
                        Text(verbatim: f.poster).font(.rounded(.caption)).foregroundStyle(Theme.ink)
                        + Text(verbatim: "  ")
                        + Text(verbatim: f.text ?? "").font(.caption).foregroundStyle(Theme.inkSecondary)
                    } else {
                        Text("Empty table", comment: "Food Circle widget when nothing is up for grabs").font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func row<Detail: View>(_ kind: WidgetKind, icon: String, hue: Hue, title: Text, count: Int = 0,
                                   thumbnail: String? = nil, @ViewBuilder detail: () -> Detail) -> some View {
        Link(destination: kind.link(bubble: entry.snapshot.bubbleID)) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14, weight: .bold)).foregroundStyle(hue.onFill)
                    .frame(width: 32, height: 32).background(Circle().fill(hue.gradient))
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.rounded(.caption2)).foregroundStyle(hue.text).lineLimit(1)
                    detail().lineLimit(2)
                }
                Spacer(minLength: 4)
                if let thumbnail, let url = WidgetStore.directory?.appending(path: thumbnail),
                   let image = UIImage(contentsOfFile: url.path()) {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                }
                if count > 0 {
                    Text(verbatim: count > 99 ? "99+" : "\(count)")
                        .font(.rounded(.caption2)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(kind == .chat ? Theme.danger : hue.deep))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous).fill(hue.wash))
        }
    }
}
