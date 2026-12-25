import Foundation
import SQLite3

/// Read only Devin Desktop's Plan Info snapshot. No CLI sessions or account tokens.
struct DevinUsageProvider: UsageProviderService {
    static let shared = DevinUsageProvider()
    let provider: Provider = .devin
    var database = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Devin/User/globalStorage/state.vscdb")

    var isAvailable: Bool { FileManager.default.isReadableFile(atPath: database.path) }

    func hasCredentials(for profile: Profile) -> Bool { isAvailable }

    func fetchUsage(for profile: Profile) async throws -> ClaudeUsage {
        try await read()
    }

    func read() async throws -> ClaudeUsage {
        switch await Self.snapshot(at: database) {
        case .single(let data): return try Self.usage(from: data)
        case .multiple:
            throw AppError(code: .apiInvalidResponse, message: "devin.multiple".localized)
        case .unavailable: throw Self.unavailable
        }
    }

    private enum Snapshot: Sendable {
        case single(Data), multiple, unavailable
    }

    @concurrent
    private static func snapshot(at database: URL) async -> Snapshot {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return .unavailable
        }
        sqlite3_busy_timeout(db, 500)
        // Never choose between multiple cached accounts by row order.
        let sql = """
            SELECT json_object('planName', json_extract(value, '$.planName'),
                               'billingStrategy', json_extract(value, '$.billingStrategy'),
                               'quota', json_extract(value, '$.quota'))
            FROM ItemTable WHERE key GLOB 'windsurf.reactSettings.cachedPlanInfoData:*' LIMIT 2
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(statement, 0) else { return .unavailable }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return .single(data)
        case SQLITE_ROW: return .multiple
        default: return .unavailable
        }
    }

    private static var unavailable: AppError {
        AppError(code: .apiInvalidResponse, message: "devin.unavailable".localized, isRecoverable: true)
    }

    static func usage(from data: Data, now: Date = Date()) throws -> ClaudeUsage {
        guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              info["billingStrategy"] as? String == "quota",
              let quota = info["quota"] as? [String: Any] else { throw unavailable }

        var usage = ClaudeUsage.empty
        usage.planType = info["planName"] as? String
        usage.weeklyLimit = 0
        usage.hasSessionLimit = false
        usage.hasWeeklyLimit = false
        usage.sessionResetKnown = false
        usage.weeklyResetKnown = false
        usage.lastUpdated = now

        func number(_ key: String) -> Double? {
            guard let n = quota[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return n.doubleValue
        }

        for window in [UsageQuota.Window.daily, .weekly] {
            let name = window.rawValue
            guard quota["hide\(name.capitalized)Quota"] as? Bool != true,
                  let remaining = number(name + "RemainingPercent"), (0...100).contains(remaining),
                  let reset = number(name + "ResetAtUnix"), reset > now.timeIntervalSince1970,
                  reset <= now.timeIntervalSince1970 + (window == .daily ? 2 : 8) * 86400 else { continue }
            let date = Date(timeIntervalSince1970: reset)
            let used = 100 - remaining
            usage.quotas.append(UsageQuota(id: "devin-" + name, titleKey: "Devin",
                                           window: window, usedPercentage: used, resetTime: date))
            if window == .daily {
                usage.hasSessionLimit = true
                usage.sessionPercentage = used
                // Only the daily quota row knows the correct pace, unlike the 5h slot.
                usage.sessionResetTime = date
            } else {
                usage.hasWeeklyLimit = true
                usage.weeklyPercentage = used
                usage.weeklyResetTime = date
                usage.weeklyResetKnown = true
            }
        }
        guard !usage.quotas.isEmpty else { throw unavailable }
        return usage
    }
}
