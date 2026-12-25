import XCTest
@testable import Claude_Usage

@MainActor
final class DevinProviderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testWeeklyOnly() throws {
        let usage = try DevinUsageProvider.usage(from: """
        Max · 90% remaining (resets in 1d 12h)
        Fetching account usage…
        Usage
         Weekly ■■■■■■■■■■■■■■■■■■■■  10% used · resets in 1d 12h
         Extra usage balance $10.00
        """, now: now)
        XCTAssertEqual(usage.planType, "Max")
        XCTAssertFalse(usage.hasSessionLimit)
        XCTAssertTrue(usage.hasWeeklyLimit)
        XCTAssertEqual(usage.quotas.map(\.window), [.weekly])
        XCTAssertEqual(usage.weeklyPercentage, 10)
        XCTAssertEqual(usage.knownWeeklyResetTime, now.addingTimeInterval(129600))
        XCTAssertEqual(usage.sessionLimit + usage.weeklyLimit, 0)
    }

    func testDailyAndWeekly() throws {
        let usage = try DevinUsageProvider.usage(from: "Fetching account usage…\r Daily ■ 23.5% used · resets in 42m\r Weekly ■ 100% used", now: now)
        XCTAssertEqual(usage.quotas.map(\.window), [.daily, .weekly])
        XCTAssertEqual(usage.sessionPercentage, 23.5)
        XCTAssertEqual(usage.weeklyPercentage, 100)
        XCTAssertEqual(usage.quotas.first?.resetTime, now.addingTimeInterval(2520))
        XCTAssertNil(usage.knownSessionResetTime)
        XCTAssertNil(usage.knownWeeklyResetTime)
    }

    func testNoGuessFromStatusOrMalformedOutput() {
        for text in ["Max · 90% remaining", "Weekly 0% used", "Fetching account usage…\nWeekly ■ 101% used"] {
            XCTAssertThrowsError(try DevinUsageProvider.usage(from: text))
        }
    }

    func testOnlySubmitSelectedBuiltin() {
        let step = DevinUsageProvider.steps[1]
        XCTAssertFalse(step.matches("/usage"))
        XCTAssertFalse(step.matches("┃ /custom  Show session usage of credits / ACUs"))
        XCTAssertTrue(step.matches("┃ /usage     Show session usage of credits / ACUs"))
    }

    func testInteractiveQuotaRead() async throws {
        // A fake CLI waits for the expected keystrokes in raw terminal mode.
        let script = #"""
        /bin/stty raw -echo
        printf 'Max · 90%% remaining (resets in 1d 12h)'
        test "$(/bin/dd bs=1 count=6 2>/dev/null)" = "/usage" || exit 1
        printf '┃ /usage    Show session usage of credits / ACUs'
        /bin/dd bs=1 count=1 >/dev/null 2>&1
        printf 'Fetching account usage…\rWeekly ■ 10%% used · resets in 1d 12h\rExtra usage balance'
        /bin/dd bs=1 count=1 >/dev/null 2>&1
        """#
        let text = try await AntigravityProcessRunner.runTerminal(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            steps: DevinUsageProvider.steps, timeout: 5)
        XCTAssertEqual(try DevinUsageProvider.usage(from: text).weeklyPercentage, 10)
    }

    func testUnrecognizedMenuTimesOut() async throws {
        do {
            _ = try await AntigravityProcessRunner.runTerminal(
                executable: URL(fileURLWithPath: "/bin/cat"), arguments: [],
                steps: DevinUsageProvider.steps, timeout: 0.25)
            XCTFail("Expected the terminal deadline to fire")
        } catch AntigravityProcessRunner.RunError.ioFailed(let code) {
            XCTAssertEqual(code, ETIMEDOUT)
        }
    }
}
