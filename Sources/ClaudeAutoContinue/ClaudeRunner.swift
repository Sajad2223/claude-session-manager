import Foundation

/// Raw result of one process launch.
struct RawRunResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let launchError: String?
}

/// Resolves the `claude` binary, runs a non-interactive resume, and classifies the result.
enum ClaudeRunner {

    // Cache the resolved binary path for the session.
    private static var cachedBinary: String?

    /// Find the `claude` executable robustly.
    /// On THIS machine it's the Homebrew cask native build at /opt/homebrew/bin/claude,
    /// but we don't assume that: try a login shell's PATH first, then common locations.
    static func resolveBinary() -> String? {
        if let c = cachedBinary { return c }

        // 1. Ask a login shell — picks up the user's real PATH (homebrew, nvm, etc.).
        if let viaShell = runForOutput("/bin/zsh", ["-lc", "command -v claude"]),
           let first = viaShell.split(separator: "\n").first.map(String.init),
           FileManager.default.isExecutableFile(atPath: first) {
            cachedBinary = first
            return first
        }

        // 2. Probe common install locations.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "/opt/homebrew/Caskroom/claude-code/current/claude",
        ]
        // 3. npm global bin, if npm is around.
        var all = candidates
        if let npmRoot = runForOutput("/bin/zsh", ["-lc", "npm prefix -g"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !npmRoot.isEmpty {
            all.append("\(npmRoot)/bin/claude")
        }
        for path in all where FileManager.default.isExecutableFile(atPath: path) {
            cachedBinary = path
            return path
        }
        return nil
    }

    /// Run one headless resume. `prompt` is the message to send (resume prompt or "Continue").
    /// Returns the raw process result. `onLaunch` hands the live Process back so the caller
    /// can terminate it on Stop.
    static func runResume(sessionId: String,
                          cwd: String,
                          prompt: String,
                          skipPermissions: Bool,
                          onLaunch: @escaping (Process) -> Void) async -> RawRunResult {
        guard let binary = resolveBinary() else {
            return RawRunResult(exitCode: -1, stdout: "", stderr: "",
                                launchError: "Could not find the `claude` binary. Is Claude Code installed and on your PATH?")
        }

        var claudeArgs = ["-p", "--resume", sessionId, "--output-format", "json"]
        if skipPermissions { claudeArgs.append("--dangerously-skip-permissions") }
        claudeArgs.append(prompt)

        // We launch through a *login* zsh so PATH/node are populated, cd into the
        // session's real working directory (resume is scoped to the project dir), then
        // exec the resolved binary. Passing the prompt as a positional arg avoids all
        // shell-quoting hazards. stdin is /dev/null — verified to remove the ~3s
        // "no stdin data received" stall in headless runs.
        let script = #"export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"; cd "$1" && shift && exec "$@""#
        let shellArgs = ["-lc", script, "_claudeac", cwd, binary] + claudeArgs

        return await withCheckedContinuation { (cont: CheckedContinuation<RawRunResult, Never>) in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = shellArgs
                proc.standardInput = FileHandle.nullDevice
                let outPipe = Pipe(); let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                // Read both pipes on separate queues to avoid buffer-fill deadlock.
                var outData = Data(); var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave()
                }

                do {
                    try proc.run()
                } catch {
                    cont.resume(returning: RawRunResult(exitCode: -1, stdout: "", stderr: "",
                                                        launchError: "Failed to launch claude: \(error.localizedDescription)"))
                    return
                }
                onLaunch(proc)
                proc.waitUntilExit()
                group.wait()
                cont.resume(returning: RawRunResult(
                    exitCode: proc.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errData, as: UTF8.self),
                    launchError: nil))
            }
        }
    }

    // MARK: classification

    /// Turn a raw run into a RunOutcome. This is where all the verified-behavior logic
    /// lives (see probe notes in the README).
    static func classify(_ raw: RawRunResult, completionToken: String) -> RunOutcome {
        if let err = raw.launchError {
            return .error(message: err)
        }

        // The `json` output format prints a single object. The shell-snapshot line
        // ("Shell cwd was reset to …") goes to stderr, so stdout should be clean — but
        // we still extract defensively.
        if let obj = extractResultObject(from: raw.stdout) {
            let isError = obj["is_error"] as? Bool ?? false
            let status = (obj["api_error_status"] as? Int)
                ?? (obj["api_error_status"] as? NSNumber)?.intValue
            let text = (obj["result"] as? String) ?? ""

            if isError {
                if status == 429 || looksLikeLimit(text) {
                    return .limited(resetDate: ResetTimeParser.parse(text), rawMessage: text)
                }
                let msg = text.isEmpty ? "API error (status \(status.map(String.init) ?? "?"))" : text
                return .error(message: msg)
            }

            // Success envelope. Rarely a limit can be reported inside a non-error result.
            if looksLikeLimit(text), let reset = ResetTimeParser.parse(text) {
                return .limited(resetDate: reset, rawMessage: text)
            }
            if text.contains(completionToken) {
                return .done(resultText: text)
            }
            return .paused(resultText: text)
        }

        // No JSON on stdout → a hard failure (bad session id, binary error, etc.).
        let msg = raw.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeLimit(msg) {
            return .limited(resetDate: ResetTimeParser.parse(msg), rawMessage: msg)
        }
        let detail = msg.isEmpty ? "No JSON output (exit \(raw.exitCode))." : msg
        return .error(message: detail)
    }

    static func looksLikeLimit(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        let lower = s.lowercased()
        return lower.contains("usage limit")
            || lower.contains("rate limit")
            || lower.contains("limit reached")
            || lower.contains("too many requests")
    }

    /// Find the `{"type":"result",…}` object in stdout: try the whole string, then any
    /// single line, returning the first object that has a `type` field.
    private static func extractResultObject(from stdout: String) -> [String: Any]? {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           obj["type"] != nil {
            return obj
        }
        for line in trimmed.split(separator: "\n").reversed() {
            if let data = line.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               obj["type"] != nil {
                return obj
            }
        }
        return nil
    }

    // MARK: tiny synchronous helper used only during binary resolution

    private static func runForOutput(_ launchPath: String, _ args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let s = String(decoding: data, as: UTF8.self)
        return s.isEmpty ? nil : s
    }
}
