import Foundation

/// Read the signed-in CLI's built-in account panel. The Desktop Plan Info
/// snapshot can stay at 100% remaining even after substantial CLI usage.
final class DevinUsageProvider: UsageProviderService {
    static let shared = DevinUsageProvider()
    let provider: Provider = .devin
    private var pending: Task<ClaudeUsage, Error>?

    private var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent("devin") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    var isAvailable: Bool { executable != nil }
    func hasCredentials(for profile: Profile) -> Bool { isAvailable }
    func fetchUsage(for profile: Profile) async throws -> ClaudeUsage { try await read() }

    func read() async throws -> ClaudeUsage {
        if let pending { return try await pending.value }
        guard let executable else { throw Self.unavailable }
        let task = Task {
            let text: String
            do {
                text = try await AntigravityProcessRunner.runTerminal(
                    executable: executable,
                    arguments: ["--process-model", "in-process", "--respect-workspace-trust", "false"],
                    steps: Self.steps, timeout: 20)
            } catch {
                // Never log the transcript, which can contain personal information.
                throw Self.unavailable
            }
            return try Self.usage(from: text)
        }
        pending = task
        defer { pending = nil }
        return try await task.value
    }

    nonisolated static var steps: [AntigravityProcessRunner.TerminalStep] {
        [
            .init(matches: { $0.contains("remaining (resets in") || $0.contains("state=idle:app=devin") },
                  input: "/usage"),
            // Never press Return on text that could be interpreted as a prompt.
            .init(matches: { $0.range(of: #"┃[ \t]+/usage[ \t]+Show session usage of credits / ACUs"#,
                                      options: .regularExpression) != nil }, input: "\r"),
            .init(matches: { $0.contains("Fetching account usage") && $0.contains("% used")
                && ($0.contains("Extra usage balance") || $0.contains("No usage yet in this session")
                    || $0.contains("state=idle:app=devin")) }, input: "\u{04}")
        ]
    }

    private static var unavailable: AppError {
        AppError(code: .apiInvalidResponse, message: "devin.unavailable".localized)
    }

    static func usage(from text: String, now: Date = Date()) throws -> ClaudeUsage {
        guard let marker = text.range(of: "Fetching account usage") else { throw unavailable }
        let panel = text[marker.upperBound...]
        var usage = ClaudeUsage.empty
        usage.weeklyLimit = 0
        usage.hasSessionLimit = false
        usage.hasWeeklyLimit = false
        usage.sessionResetKnown = false
        usage.weeklyResetKnown = false
        usage.lastUpdated = now
        if let plan = text.firstMatch(of: #/\b(Max|Pro|Teams|Free) +· +[0-9.]+% remaining/#) {
            usage.planType = String(plan.1)
        }
        for line in panel.split(whereSeparator: \.isNewline) {
            guard let row = line.firstMatch(of: #/^\s*(Daily|Weekly)\s+[^0-9%]*([0-9]+(?:\.[0-9]+)?)% used\b/#),
                  let used = Double(row.2), (0...100).contains(used) else { continue }
            let window: UsageQuota.Window = row.1 == "Daily" ? .daily : .weekly
            guard !usage.quotas.contains(where: { $0.window == window }) else { continue }
            let reset = resetDate(line, now: now)
            usage.quotas.append(UsageQuota(id: "devin-" + window.rawValue, titleKey: "Devin",
                                           window: window, usedPercentage: used, resetTime: reset))
            if window == .daily {
                usage.hasSessionLimit = true
                usage.sessionPercentage = used
                // Only the daily quota row knows the correct pace, unlike the 5h slot.
                if let reset { usage.sessionResetTime = reset }
            } else {
                usage.hasWeeklyLimit = true
                usage.weeklyPercentage = used
                if let reset {
                    usage.weeklyResetTime = reset
                    usage.weeklyResetKnown = true
                }
            }
        }
        guard !usage.quotas.isEmpty else { throw unavailable }
        return usage
    }

    private static func resetDate(_ line: Substring, now: Date) -> Date? {
        guard let match = line.firstMatch(of: #/resets in ((?:[0-9]+[dhms] *)+)\s*$/#) else { return nil }
        let units: [Substring: Double] = ["d": 86400, "h": 3600, "m": 60, "s": 1]
        var seconds = 0.0
        for part in match.1.matches(of: #/([0-9]+)([dhms])/#) {
            guard let n = Double(part.1), let scale = units[part.2] else { return nil }
            seconds += n * scale
        }
        return seconds > 0 && seconds <= 604800 ? now.addingTimeInterval(seconds) : nil
    }
}
