import Foundation
import Testing
@testable import IrnBruInstallation

@Test func awsPackageRejectsUnreviewedBytes() {
    for data in [Data(), Data("not the pinned AWS installer".utf8)] {
        #expect(throws: (any Error).self) { try AWSCatalog.validatePackage(data) }
    }
}
