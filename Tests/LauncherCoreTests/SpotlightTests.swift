import Foundation
import Testing
@testable import LauncherCore

/// Asks the real index of this Mac. Opt-in, because a Mac may have Spotlight switched off: `make test-system`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FORCEQUITTER_SYSTEM_TESTS"] != nil))
struct SpotlightTests {
    @Test func theIndexOfThisMacFindsAnAppByPartOfItsName() async throws {
        var answers: [[Hit]] = []
        let spotlight = Spotlight { answers.append($0) }
        spotlight.start("system settings")
        for _ in 0..<100 where answers.last?.isEmpty != false { try await Task.sleep(for: .milliseconds(50)) }
        spotlight.stop()

        let hits = try #require(answers.last)
        let app = try #require(hits.first, "Spotlight found nothing; is it switched on?")
        // Apps lead, and they are named the way Finder names them.
        #expect(app.kind == .app && app.name.localizedCaseInsensitiveContains("system settings") && !app.name.hasSuffix(".app"))
        // Nothing from inside a bundle or the Library makes it into the list.
        #expect(hits.allSatisfy { hit in hit.kind == .app || !hit.path.contains(".app/") && !hit.path.contains("/Library/") })
        print("spotlight:", hits.map { "\($0.name) [\($0.kind)]" })
    }
}
