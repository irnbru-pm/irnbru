import AppKit
import IrnBruCore

@MainActor enum ApprovalChime {
    private static let sound = load("ApprovalChime.m4a")
    private static let backgroundSound = load("BackgroundApprovalChime.wav")

    private static func load(_ name: String) -> NSSound? {
        Bundle.main.url(forResource: name, withExtension: nil)
            .flatMap { NSSound(contentsOf: $0, byReference: false) }
    }

    static func play(takesFocus: Bool) {
        guard AppPreferences.playApprovalSound else { return }
        let useBackgroundSound = !takesFocus && AppPreferences.varyApprovalSoundByFocus
        let chime = useBackgroundSound ? backgroundSound ?? sound : sound
        chime?.play()
    }
}
