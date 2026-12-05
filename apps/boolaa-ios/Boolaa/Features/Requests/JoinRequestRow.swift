import SwiftUI

/// One pending join request with its vote progress and Approve / Reject (Settings and Home).
struct JoinRequestRow: View {
    var request: JoinRequest
    var memberIDs: Set<UUID>
    var maxSize: Int
    var myID: UUID?
    var onApprove: () async -> Void
    var onReject: () async -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let memberCount = memberIDs.count
        let needed = JoinRequest.approvalsNeeded(memberCount: memberCount)
        let approvals = request.countedApprovals(memberIDs: memberIDs)
        let waitingForSeat = JoinRequest.isWaitingForSeat(approvals: approvals, memberCount: memberCount, maxSize: maxSize)
        let alreadyApproved = myID.map(request.approverIds.contains) ?? false
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize { AvatarView(user: request.user, size: 40).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: request.user?.displayName ?? String(localized: "Someone")).font(.rounded(.headline)).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if waitingForSeat {
                    Text("Approved, waiting for a free spot", comment: "Join request has a majority but the bubble is full")
                        .font(.subheadline).foregroundStyle(Theme.brandText).lineLimit(2)
                } else {
                    Text("\(approvals) of \(needed) approvals", comment: "Join request progress: approvals so far of approvals needed")
                        .font(.subheadline).foregroundStyle(Theme.inkSecondary).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if !alreadyApproved {
                Button { Task { await onApprove() } } label: {
                    CircleIcon(systemName: "checkmark", hue: .mint, size: 42, filled: true)
                }
                .buttonStyle(.squishIcon)
                .accessibilityLabel("Approve")
                .accessibilityIdentifier("approve-request")
            } else {
                Text("Approved", comment: "Shown instead of the approve button when you already approved").font(.rounded(.caption)).foregroundStyle(Hue.mint.text).lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Hue.mint.wash, in: Capsule())
            }
            Button { Task { await onReject() } } label: {
                Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.dangerText)
                    .frame(width: 42, height: 42).background(Circle().fill(Theme.danger.opacity(0.12))).minimumHitTarget()
            }
            .buttonStyle(.squishIcon)
            .accessibilityLabel("Reject")
            .accessibilityIdentifier("reject-request")
        }
        .card()
    }
}
