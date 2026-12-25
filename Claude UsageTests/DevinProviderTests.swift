import XCTest
import SQLite3
@testable import Claude_Usage

@MainActor
final class DevinProviderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func parse(_ fields: String) throws -> ClaudeUsage {
        let json = #"{"billingStrategy":"quota","planName":"Max","quota":{\#(fields)}} "#
        return try DevinUsageProvider.usage(from: Data(json.utf8), now: now)
    }

    func testDailyAndWeekly() throws {
        let usage = try parse(#""dailyRemainingPercent":76.5,"dailyResetAtUnix":1800003600,"weeklyRemainingPercent":0,"weeklyResetAtUnix":1800086400"#)
        XCTAssertEqual(usage.quotas.map(\.window), [.daily, .weekly])
        XCTAssertEqual(usage.sessionPercentage, 23.5)
        XCTAssertEqual(usage.weeklyPercentage, 100)
        XCTAssertEqual(usage.quotas.first?.resetTime, now.addingTimeInterval(3600))
        XCTAssertNil(usage.knownSessionResetTime)
        XCTAssertEqual(usage.knownWeeklyResetTime, now.addingTimeInterval(86400))
        XCTAssertEqual(usage.sessionLimit + usage.weeklyLimit, 0)
        XCTAssertEqual(usage.planType, "Max")
    }

    func testHiddenOrExpiredWindows() throws {
        let usage = try parse(#""hideDailyQuota":true,"dailyRemainingPercent":100,"dailyResetAtUnix":1800003600,"weeklyRemainingPercent":100,"weeklyResetAtUnix":1800086400"#)
        XCTAssertFalse(usage.hasSessionLimit)
        XCTAssertTrue(usage.hasWeeklyLimit)
        XCTAssertEqual(usage.quotas.map(\.window), [.weekly])
        XCTAssertEqual(usage.weeklyPercentage, 0)
        XCTAssertThrowsError(try parse(#""weeklyRemainingPercent":85,"weeklyResetAtUnix":1800000000"#))
        for value in ["false", "null", "-1", "101", #""25""#] {
            XCTAssertThrowsError(try parse(#""dailyRemainingPercent":\#(value),"dailyResetAtUnix":1800003600"#))
        }
    }

    func testDesktopDatabase() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let reset = Int(Date().timeIntervalSince1970) + 3600
        let sql = """
        CREATE TABLE ItemTable (key TEXT, value BLOB);
        INSERT INTO ItemTable VALUES ('unrelated','invalid');
        INSERT INTO ItemTable VALUES ('windsurf.reactSettings.cachedPlanInfoData:test',
          '{"billingStrategy":"quota","quota":{"weeklyRemainingPercent":30,"weeklyResetAtUnix":\(reset)}}');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let reader = DevinUsageProvider(database: url)
        let usage = try await reader.read()
        XCTAssertEqual(usage.weeklyPercentage, 70)
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO ItemTable VALUES ('windsurf.reactSettings.cachedPlanInfoData:other','{}')", nil, nil, nil), SQLITE_OK)
        do {
            _ = try await reader.read()
            XCTFail("Ambiguous snapshots should fail")
        } catch {
            XCTAssertEqual((error as? AppError)?.message, "devin.multiple".localized)
        }
    }
}
