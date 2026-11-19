import AppKit
import Testing
@testable import IrnBruUI

@Test func packageHomepagesAllowOnlyWebLinks() {
    for value in ["file:///etc/passwd", "javascript:alert(1)", "ssh://example.com", "https://user:pass@example.com", "https://example.com\n", "/relative"] {
        #expect(PackageInformation.homepageURL(value) == nil)
    }
    #expect(PackageInformation.homepageURL("https://example.com/project")?.absoluteString == "https://example.com/project")
}

@Test func packageMetadataIsPlainBoundedText() throws {
    let value = try PackageInformation.decode(Data(#"{"desc":"Line one\nLine two","homepage":"file:///tmp/no"}"#.utf8))
    #expect(value.description == "Line one Line two")
    #expect(value.homepage == nil)
    let missing = try PackageInformation.decode(Data("{}".utf8))
    #expect(missing.description == "Description unavailable.")
}

@Test @MainActor func packageInformationLoadsDuringModalRunLoop() throws {
    _ = NSApplication.shared
    let view = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
    view.show(package: "gh")
    let deadline = Date().addingTimeInterval(3)
    while view.homepageButton.isHidden && Date() < deadline {
        RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.02))
    }
    #expect(view.descriptionLabel.stringValue == "GitHub’s command-line tool.")
    #expect(!view.homepageButton.isHidden)
    #expect(view.homepageButton.attributedTitle.string == "https://cli.github.com")
    view.show(package: nil)
    #expect(view.homepageButton.isHidden)
}

@Test @MainActor func catalogInformationSanitizesTextAndResetsHomepage() {
    _ = NSApplication.shared
    let view = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 490, height: 88))
    view.show(description: "A package\nDescription", homepage: "https://example.com")
    #expect(view.descriptionLabel.stringValue == "A package Description")
    #expect(!view.homepageButton.isHidden)
    view.show(description: nil, homepage: "file:///etc/passwd")
    #expect(view.descriptionLabel.stringValue == "Description unavailable.")
    #expect(view.homepageButton.isHidden)
}
