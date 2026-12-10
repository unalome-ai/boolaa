import SwiftUI

// Polls in chat (docs/boolaa-spec.md, "Polls"): the "New poll" sheet, the poll card and the "Votes" sheet.

enum PollText {
    /// "3 votes" (plural rules per language).
    static func votes(_ count: Int) -> String { String(localized: "\(count) votes") }

    /// The summary under a poll: distinct voters, or "No votes yet".
    static func summary(voters: Int) -> String {
        voters == 0 ? String(localized: "No votes yet") : votes(voters)
    }

    /// "Poll", "Poll · Multiple answers", "Poll · Closed".
    static func label(multiple: Bool, closed: Bool) -> String {
        var parts = [String(localized: "Poll")]
        if multiple { parts.append(String(localized: "Multiple answers")) }
        if closed { parts.append(String(localized: "Closed")) }
        return parts.joined(separator: " · ")
    }

    /// "Pizza, 2 votes, 40 percent".
    static func option(_ text: String, count: Int, percent: Int) -> String {
        String(localized: "\(text), \(count) votes, \(percent) percent")
    }

    /// "3 votes, show who voted".
    static func summaryA11y(voters: Int) -> String {
        A11y.join([summary(voters: voters), String(localized: "Show who voted")])
    }
}

/// "New poll": question, 2-10 options (a new field appears when the last one gets text), "Allow multiple answers".
/// Keeps its text when sending fails.
struct PollComposerSheet: View {
    var hue: Hue = .grape
    /// Posts the poll; returns the user-facing error, nil on success (the sheet closes).
    var onSend: (_ question: String, _ options: [String], _ multiple: Bool) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var options = ["", ""]
    @State private var multiple = false
    @State private var busy = false
    @State private var error: String?
    @State private var sent = 0
    @FocusState private var focus: Field?

    private enum Field: Hashable { case question, option(Int) }

    private var canSend: Bool { !busy && PollRules.canSend(question: question, options: options) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle(Text("Question"))
                        TextField(String(localized: "Ask something…"), text: $question, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($focus, equals: .question)
                            .padding(.vertical, 12)
                            .fieldShell(focused: focus == .question)
                            .onChange(of: question) { _, value in
                                if value.count > PollRules.maxQuestion { question = String(value.prefix(PollRules.maxQuestion)) }
                            }
                            .accessibilityLabel(Text("Question"))
                            .accessibilityIdentifier("poll-question")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle(Text("Options"))
                        ForEach(options.indices, id: \.self) { index in
                            optionField(index)
                        }
                    }

                    Toggle(isOn: $multiple) {
                        Text("Allow multiple answers").font(.rounded(.body, weight: .semibold))
                    }
                    .tint(hue.fill)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
                    .accessibilityIdentifier("poll-multiple")

                    Button {
                        Task { await send() }
                    } label: {
                        if busy { ProgressView() } else { Label("Send poll", systemImage: "chart.bar.fill") }
                    }
                    .buttonStyle(PrimaryButtonStyle(hue: hue))
                    .disabled(!canSend)
                    .accessibilityIdentifier("poll-send")
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(Text("New poll"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { focus = .question }
            .errorAlert($error)
            .haptic(.send, trigger: sent)
        }
        .accessibilityIdentifier("poll-sheet")
    }

    private func sectionTitle(_ text: Text) -> some View {
        text.font(.rounded(.subheadline, weight: .heavy)).foregroundStyle(Theme.inkSecondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func optionField(_ index: Int) -> some View {
        let n = index + 1
        return HStack(spacing: 8) {
            TextField(String(localized: "Option \(n)"), text: Binding(
                get: { index < options.count ? options[index] : "" },
                set: { value in
                    guard index < options.count else { return }
                    options[index] = String(value.prefix(PollRules.maxOptionLength))
                    options = PollRules.fields(after: options)
                }))
                .focused($focus, equals: .option(index))
                .submitLabel(index + 1 < options.count ? .next : .done)
                .onSubmit { if index + 1 < options.count { focus = .option(index + 1) } }
                .fieldShell(focused: focus == .option(index))
                .accessibilityIdentifier("poll-option-\(n)")
            if PollRules.canRemove(fieldCount: options.count) {
                Button {
                    withAnimation(Motion.snappy) {
                        options.remove(at: index)
                        options = PollRules.fields(after: options)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.inkSecondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Theme.field))
                        .minimumHitTarget()
                }
                .buttonStyle(.squishIcon)
                .accessibilityLabel(Text("Remove option \(n)"))
                .accessibilityIdentifier("poll-option-remove-\(n)")
                .transition(.opacity)
            }
        }
    }

    private func send() async {
        guard canSend else { return }
        busy = true
        defer { busy = false }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if let failure = await onSend(q, PollRules.cleanedOptions(options), multiple) {
            error = failure
        } else {
            sent += 1
            dismiss()
        }
    }
}

/// A poll message: label, question, one row per option (check mark, text, count, a bar filled to its share),
/// the vote summary and "Poll closed". In the sender's bubble style, full width of the column.
struct PollCard: View {
    var poll: Poll
    var tally: PollTally
    var isMine: Bool
    var bubbleHue: Hue
    var senderHue: Hue
    var tail: Bool
    var onVote: (UUID) -> Void
    var onShowVotes: () -> Void

    private var feature: Hue { Feature.chat.hue }
    private var shape: UnevenRoundedRectangle { ChatBubbleStyle.shape(isMine: isMine, tail: tail) }
    private var onCard: Color { isMine ? bubbleHue.onFill : Theme.ink }
    private var secondary: Color { isMine ? bubbleHue.onFill.opacity(0.85) : Theme.inkSecondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(verbatim: PollText.label(multiple: poll.multiple, closed: poll.isClosed))
            } icon: {
                Image(systemName: "chart.bar.fill")
            }
            .font(.rounded(.caption, weight: .heavy))
            .foregroundStyle(isMine ? bubbleHue.onFill : feature.text)
            .accessibilityAddTraits(.isHeader)

            Text(verbatim: poll.question)
                .font(.body.weight(.bold))
                .foregroundStyle(onCard)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(tally.options) { row in optionRow(row) }
            }

            HStack(spacing: 8) {
                Button(action: onShowVotes) {
                    Text(verbatim: PollText.summary(voters: tally.voters))
                        .font(.rounded(.footnote))
                        .underline(tally.voters > 0)
                        .foregroundStyle(secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: PollText.summaryA11y(voters: tally.voters)))
                .accessibilityIdentifier("poll-summary")
                Spacer(minLength: 0)
                if poll.isClosed {
                    Label { Text("Poll closed") } icon: { Image(systemName: "lock.fill") }
                        .font(.rounded(.caption))
                        .foregroundStyle(secondary)
                        .accessibilityIdentifier("poll-closed")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isMine {
                shape.fill(bubbleHue.gradient).shadow(color: bubbleHue.fill.opacity(0.4), radius: 8, y: 4)
            } else {
                shape.fill(Theme.card)
                    .overlay(shape.fill(senderHue.wash))
                    .overlay(alignment: .leading) { Rectangle().fill(senderHue.fill).frame(width: 3) }
                    .clipShape(shape)
                    .shadow(color: Color(light: Color(hex: 0x2A1B5E, opacity: 0.08), dark: .black.opacity(0.28)), radius: 12, x: 0, y: 6)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-poll-card")
    }

    private func optionRow(_ row: PollOptionTally) -> some View {
        let icon = poll.multiple ? (row.mine ? "checkmark.square.fill" : "square") : (row.mine ? "checkmark.circle.fill" : "circle")
        let rowShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 0) {
            Button { onVote(row.option.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(row.mine ? feature.text : Theme.inkSecondary)
                        .contentTransition(.symbolEffect(.replace))
                    Text(verbatim: row.option.text)
                        .font(.subheadline.weight(row.mine ? .bold : .medium))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(poll.isClosed)
            .accessibilityLabel(Text(verbatim: PollText.option(row.option.text, count: row.count, percent: row.percent)))
            .accessibilityValue(row.mine ? Text("Selected") : Text(verbatim: ""))
            .accessibilityAddTraits(row.mine ? [.isToggle, .isSelected] : .isToggle)
            .accessibilityIdentifier("poll-option")

            Button(action: onShowVotes) {
                Text(verbatim: "\(row.count)")
                    .font(.rounded(.subheadline, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(row.count > 0 ? feature.text : Theme.inkSecondary)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            .accessibilityIdentifier("poll-option-count")
        }
        .background(alignment: .leading) {
            GeometryReader { geo in
                Rectangle()
                    .fill(feature.fill.opacity(row.mine ? 0.34 : 0.14))
                    .frame(width: geo.size.width * row.share)
                    .animation(Motion.snappy, value: row.share)
            }
            .accessibilityHidden(true)
        }
        .background(Theme.card)
        .clipShape(rowShape)
        .overlay(rowShape.strokeBorder(row.mine ? feature.fill : Theme.hairline, lineWidth: row.mine ? 1.5 : 1))
        .animation(Motion.snappy, value: row.mine)
    }
}

/// "Votes": each option with the avatars and names of who picked it (yours as "You"); "No votes" when empty.
struct PollVotesSheet: View {
    var poll: Poll
    var tally: PollTally
    var me: UUID?
    var profile: (UUID) -> UserProfile?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: poll.question)
                        .font(.rounded(.title3, weight: .heavy))
                        .foregroundStyle(Theme.ink)
                    ForEach(tally.options) { row in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(verbatim: row.option.text).font(.headline).foregroundStyle(Theme.ink)
                                Spacer()
                                Text(verbatim: PollText.votes(row.count))
                                    .font(.rounded(.footnote)).foregroundStyle(Feature.chat.hue.text)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            if row.voters.isEmpty {
                                Text("No votes").font(.subheadline).foregroundStyle(Theme.inkSecondary)
                            } else {
                                ForEach(row.voters, id: \.self) { user in voter(user) }
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityIdentifier("poll-votes-option")
                    }
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(Text("Votes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .accessibilityIdentifier("poll-votes-sheet")
    }

    private func voter(_ id: UUID) -> some View {
        let user = profile(id)
        let name = id == me ? String(localized: "You", comment: "Author label for your own chat messages")
            : (user?.displayName ?? String(localized: "Someone"))
        return HStack(spacing: 10) {
            AvatarView(url: user?.avatarURL, name: user?.displayName ?? name, size: 30, colorSeed: id.uuidString.lowercased())
                .accessibilityHidden(true)
            Text(verbatim: name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
        }
    }
}
