import Foundation

/// Tiny self-test for the parts we couldn't exercise against a live rate-limit (this
/// machine's auth currently returns 403, so no real 429 to capture). Run with:
///     CAC_SELFTEST=1 swift run
/// It feeds synthetic result envelopes through the REAL classify/parse code and prints
/// the verdicts, then exits. Purely a verification aid — not part of normal operation.
enum SelfTest {

    static func runIfRequested() -> Bool {
        guard ProcessInfo.processInfo.environment["CAC_SELFTEST"] == "1" else { return false }
        run()
        return true
    }

    static func run() {
        let token = kDefaultCompletionToken
        print("== ClaudeAutoContinue self-test ==\n")

        // 1. Classification of various stdout envelopes.
        let cases: [(name: String, stdout: String, stderr: String, exit: Int32)] = [
            ("normal success (paused)",
             #"{"type":"result","is_error":false,"result":"Did the thing. Stopping for now.","session_id":"x"}"#, "", 0),
            ("completion token (done)",
             #"{"type":"result","is_error":false,"result":"All finished.\n===CLAUDE_AUTOCONTINUE_DONE===","session_id":"x"}"#, "", 0),
            ("rate limit via api_error_status 429",
             #"{"type":"result","is_error":true,"api_error_status":429,"result":"Claude usage limit reached. Your limit will reset at 3pm (America/New_York).","session_id":"x"}"#, "", 1),
            ("legacy pipe-epoch limit",
             #"{"type":"result","is_error":true,"api_error_status":429,"result":"Claude AI usage limit reached|1718380800"}"#, "", 1),
            ("403 auth error (real shape seen on this machine)",
             #"{"type":"result","is_error":true,"api_error_status":403,"result":"Your organization does not have access to Claude."}"#, "", 1),
            ("hard failure, no JSON (bad session id)",
             "", "No conversation found with session ID: 00000000-0000-0000-0000-000000000000", 1),
            ("weekly limit with date",
             #"{"type":"result","is_error":true,"api_error_status":429,"result":"Usage limit reached. Resets Jun 20 at 9am (America/New_York)."}"#, "", 1),
        ]
        for c in cases {
            let raw = RawRunResult(exitCode: c.exit, stdout: c.stdout, stderr: c.stderr, launchError: nil)
            let outcome = ClaudeRunner.classify(raw, completionToken: token)
            print("• \(c.name)\n    → \(describe(outcome))")
        }

        // 2. Reset-time parser standalone.
        print("\n-- reset-time parsing --")
        let now = Date()
        for msg in [
            "resets 12:30am (America/New_York)",
            "Your limit will reset at 3pm",
            "Claude AI usage limit reached|1718380800",
            "Resets Jun 20 at 9am (America/Los_Angeles)",
            "see you next week",
        ] {
            let d = ResetTimeParser.parse(msg, now: now)
            print("• \(msg)\n    → \(d.map { ISO8601DateFormatter().string(from: $0) } ?? "nil (fallback to 15-min recheck)")")
        }

        // 3. Binary resolution.
        print("\n-- binary resolution --")
        print("• claude → \(ClaudeRunner.resolveBinary() ?? "NOT FOUND")")
        print("\nself-test done.")
    }

    private static func describe(_ o: RunOutcome) -> String {
        switch o {
        case .done(let t): return "DONE  (\(t.prefix(40))…)"
        case .limited(let d, let raw):
            let when = d.map { ISO8601DateFormatter().string(from: $0) } ?? "nil"
            return "LIMITED  reset=\(when)  msg=\"\(raw.prefix(50))\""
        case .paused(let t): return "PAUSED  (\(t.prefix(40)))"
        case .error(let m): return "ERROR  (\(m.prefix(60)))"
        }
    }
}
