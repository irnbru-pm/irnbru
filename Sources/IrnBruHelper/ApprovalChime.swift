import AppKit
import IrnBruCore

@MainActor enum ApprovalChime {
    private static let sound = Bundle.main.url(forResource: "ApprovalChime", withExtension: "m4a")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }

    static func play() {
        guard AppPreferences.playApprovalSound else { return }
        sound?.play()
    }
}
