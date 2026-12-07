import Foundation

/// Discovers Claude Code sessions by scanning `~/.claude/projects`.
///
/// Verified on-disk layout (claude 2.1.118, this machine):
///   ~/.claude/projects/<slug>/<session-id>.jsonl   — transcript, one JSON obj per line
/// There is NO `sessions-index.json` and NO `sessions/` subfolder, so summaries,
/// message counts and the real working directory all come from the transcript itself.
/// The <slug> folder name is a lossy encoding of the cwd, so we never reverse it —
/// we read the authoritative `cwd` field straight out of the records.
enum SessionScanner {

    static func projectsRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    /// Scan everything. Call off the main thread — it reads files.
    static func scanAll() -> [SessionInfo] {
        let fm = FileManager.default
        let root = projectsRoot()
        guard let projectDirs = try? fm.contentsOfDirectory(at: root,
                                                            includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles]) else { return [] }
        var out: [SessionInfo] = []
        for dir in projectDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            guard let files = try? fm.contentsOfDirectory(at: dir,
                                                          includingPropertiesForKeys: [.contentModificationDateKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                if let info = scanTranscript(at: file, projectDir: dir) {
                    out.append(info)
                }
            }
        }
        // Most recently touched first by default.
        return out.sorted { $0.lastModified > $1.lastModified }
    }

    /// Parse a single transcript file into a SessionInfo. Streams line-by-line so a
    /// multi-megabyte transcript doesn't blow up memory.
    static func scanTranscript(at url: URL, projectDir: URL) -> SessionInfo? {
        let sessionId = url.deletingPathExtension().lastPathComponent
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast

        var cwd: String?
        var summaryFromRecord: String?     // an explicit {"type":"summary"} record, if any
        var firstUserText: String?
        var messageCount = 0

        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // Read in chunks and split on newlines so we never hold the whole file.
        var buffer = Data()
        let chunkSize = 1 << 16
        func process(line: Data) {
            guard !line.isEmpty,
                  let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
            let type = obj["type"] as? String
            if cwd == nil, let c = obj["cwd"] as? String { cwd = c }
            switch type {
            case "summary":
                if summaryFromRecord == nil, let s = obj["summary"] as? String { summaryFromRecord = s }
            case "user":
                messageCount += 1
                if firstUserText == nil, let t = extractText(fromMessage: obj["message"]) {
                    firstUserText = t
                }
            case "assistant":
                messageCount += 1
            default:
                break
            }
        }

        while true {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                process(line: line)
                buffer.removeSubrange(buffer.startIndex...nl)
            }
        }
        if !buffer.isEmpty { process(line: buffer) }

        let realCwd = cwd ?? decodeSlug(projectDir.lastPathComponent)
        let projectName = URL(fileURLWithPath: realCwd).lastPathComponent
        let summary = cleanSummary(summaryFromRecord ?? firstUserText ?? "(no summary)")

        return SessionInfo(
            sessionId: sessionId,
            transcriptPath: url.path,
            projectDir: projectDir.path,
            projectName: projectName.isEmpty ? projectDir.lastPathComponent : projectName,
            cwd: realCwd,
            summary: summary,
            lastModified: modified,
            messageCount: messageCount
        )
    }

    // MARK: helpers

    /// A message's content is either a String or an array of content blocks; pull the
    /// first human-readable text out of either shape.
    private static func extractText(fromMessage message: Any?) -> String? {
        guard let msg = message as? [String: Any] else {
            if let s = message as? String { return s }
            return nil
        }
        if let s = msg["content"] as? String { return s }
        if let blocks = msg["content"] as? [[String: Any]] {
            for b in blocks {
                if (b["type"] as? String) == "text", let t = b["text"] as? String { return t }
            }
        }
        return nil
    }

    /// Trim attachment refs / whitespace and collapse to a one-liner for display.
    private static func cleanSummary(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Drop a leading attachment token like  @"/path/to/file.md"
        if s.hasPrefix("@\"") {
            if let end = s.range(of: "\"", range: s.index(s.startIndex, offsetBy: 2)..<s.endIndex) {
                s = String(s[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        s = s.replacingOccurrences(of: "\n", with: " ")
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if s.count > 200 { s = String(s.prefix(200)) + "…" }
        return s.isEmpty ? "(no summary)" : s
    }

    /// Best-effort fallback if a transcript somehow has no cwd: undo the slug encoding.
    /// Lossy (real dashes are ambiguous) — only used when the authoritative cwd is absent.
    private static func decodeSlug(_ slug: String) -> String {
        // Leading "-" becomes "/", remaining "-" become "/". This is approximate.
        var s = slug
        if s.hasPrefix("-") { s.removeFirst(); s = "/" + s }
        return s.replacingOccurrences(of: "-", with: "/")
    }
}
