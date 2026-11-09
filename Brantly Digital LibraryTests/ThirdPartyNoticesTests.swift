import Foundation
import Testing
@testable import Brantly_Digital_Library

@Suite("Third-party notices")
struct ThirdPartyNoticesTests {
    private func bundled(_ name: String) throws -> String {
        let url = try #require(WordIntegrationServer.resource(named: name), "\(name) must be bundled")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func noticesIncludeCiteprocLicenseAndCSLLicense() throws {
        let notices = try bundled("ThirdPartyNotices.txt")
        #expect(notices.contains("Copyright (c) 2009-2019 Frank Bennett"))
        #expect(notices.contains("Common Public Attribution License Version 1.0"))
        #expect(notices.contains("Attribution-ShareAlike 3.0 Unported"))
    }

    @Test func everyBundledStyleIsCredited() async throws {
        let credits = try bundled("CitationStyleCredits.txt")
        let styles = try await CitationEngine(userStyleDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("BrantlyCSL-notices-" + UUID().uuidString)).styles()
        let missing = styles.filter { !credits.contains("(\($0.id))\n") }
        #expect(missing.isEmpty, "Uncredited styles: \(missing.prefix(5).map(\.id))")
    }

    @Test func citeprocShipsWithItsLicenseHeader() throws {
        let citeproc = try bundled("citeproc.js")
        #expect(citeproc.hasPrefix("/*\nCopyright (c) 2009-2019 Frank Bennett"))
    }
}
