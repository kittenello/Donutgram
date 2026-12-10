import TelegramCore
import ChatTitleView

struct ProfileHeaderVerificationMarks {
    let fileId: Int64?
    let teamBadge: DonutgramBadge?

    init(peerId: EnginePeer.Id?, accountPeerId: EnginePeer.Id?, isMyProfile: Bool, verifiedIconFileId: Int64?) {
        let teamBadge = peerId.flatMap { donutgramBadge(peerId: $0) }
        self.teamBadge = teamBadge

        let localIconFileId: Int64?
        if isMyProfile, let peerId, peerId == accountPeerId {
            localIconFileId = DonutgramVerificationDisplay.localProfileIconFileId(accountId: peerId.toInt64())
        } else {
            localIconFileId = nil
        }
        // The local check and the third-party verifier occupy the same slot. A team badge replaces the
        // third-party verifier, while the local check can appear alongside the team badge.
        self.fileId = localIconFileId ?? (teamBadge == nil ? verifiedIconFileId : nil)
    }
}
