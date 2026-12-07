import SwiftUI

/// "Send feedback" (docs/boolaa-spec.md): problem or idea, a message, a note on what is sent, Send.
/// `onSent` runs after a successful insert; the presenter shows the thanks notice once the sheet is gone.
struct FeedbackSheet: View {
    var onSent: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(SessionStore.self) private var session
    @State private var kind: FeedbackKind = .problem
    @State private var message = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    SegmentedPill(selection: $kind, options: FeedbackKind.allCases.map {
                        .init(value: $0, label: $0.label, identifier: "feedback-kind-\($0.rawValue)")
                    })

                    VStack(alignment: .leading, spacing: 6) {
                        TextField(String(localized: kind.placeholder), text: $message, axis: .vertical)
                            .lineLimit(6...12)
                            .focused($focused)
                            .padding(.vertical, 12)
                            .boolaaField()
                            .onChange(of: message) { _, value in
                                if value.count > Feedback.maxMessage { message = String(value.prefix(Feedback.maxMessage)) }
                            }
                            .accessibilityIdentifier("feedback-message")
                        if Feedback.showsCounter(message) {
                            Text(verbatim: "\(message.count)/\(Feedback.maxMessage)")
                                .font(.caption).monospacedDigit().foregroundStyle(Theme.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }

                    Text("Sent with your account, the current bubble, the app version and your device model.",
                         comment: "Send feedback: note under the message")
                        .font(.footnote).foregroundStyle(Theme.inkSecondary)

                    Button {
                        Task { await send() }
                    } label: {
                        if busy { ProgressView() } else { Text("Send") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || !Feedback.canSend(message))
                    .accessibilityIdentifier("feedback-send")
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(Text("Send feedback", comment: "Profile row and sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { focused = true }
            .errorAlert($error)
        }
        .accessibilityIdentifier("feedback-sheet")
    }

    private func send() async {
        guard let payload = Feedback.payload(kind: kind, message: message, bubbleID: session.currentBubble?.id,
                                             language: AppLanguage.current.rawValue, device: Feedback.currentDevice)
        else { return }
        busy = true; defer { busy = false }
        do {
            try await session.api.sendFeedback(payload)
            onSent()
            dismiss()
        } catch {
            self.error = error.userMessage
        }
    }
}
