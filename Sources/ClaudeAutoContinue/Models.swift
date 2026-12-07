import Foundation
import SwiftUI

// MARK: - Defaults

/// Default resume prompt. Deliberately verbose so the resumed session tells us when it
/// is *actually* finished (by emitting the completion token) instead of just stopping.
let kDefaultResumePrompt = """
Continue exactly where you left off on the task we were already working on. Do not \
start anything new or change scope. If the task is already fully finished, don't do \
more work. When — and ONLY when — the entire task is completely done, end your final \
message with this exact line on its own:  ===CLAUDE_AUTOCONTINUE_DONE===
"""

/// The token the app watches for in the result text to decide a task is complete.
let kDefaultCompletionToken = "===CLAUDE_AUTOCONTINUE_DONE==="

/// Prompt used for "natural pause" nudges (when the run stopped without finishing and
/// without hitting a limit). Intentionally blunt — we just want it to keep going.
let kNudgePrompt = "Continue"

// MARK: - Settings

/// Per-job knobs. All have sane defaults; everything here is editable in the UI.
struct JobSettings: Codable, Equatable {
    var autoContinueAcrossPauses = true
    var maxConsecutiveNudges = 25
    var skipPermissions = false              // maps to --dangerously-skip-permissions
    var resumePrompt = kDefaultResumePrompt
    var completionToken = kDefaultCompletionToken
    var postResetBufferSeconds = 90
    var maxTotalRuns = 500                    // hard safety cap (total resume invocations)
    var maxWallClockHours = 336.0            // hard safety cap (2 weeks, covers weekly limits)

    init() {}

    // Decode defensively so older persisted files still load after we add fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoContinueAcrossPauses = try c.decodeIfPresent(Bool.self, forKey: .autoContinueAcrossPauses) ?? true
        maxConsecutiveNudges     = try c.decodeIfPresent(Int.self,  forKey: .maxConsecutiveNudges) ?? 25
        skipPermissions          = try c.decodeIfPresent(Bool.self, forKey: .skipPermissions) ?? false
        resumePrompt             = try c.decodeIfPresent(String.self, forKey: .resumePrompt) ?? kDefaultResumePrompt
        completionToken          = try c.decodeIfPresent(String.self, forKey: .completionToken) ?? kDefaultCompletionToken
        postResetBufferSeconds   = try c.decodeIfPresent(Int.self,  forKey: .postResetBufferSeconds) ?? 90
        maxTotalRuns             = try c.decodeIfPresent(Int.self,  forKey: .maxTotalRuns) ?? 500
        maxWallClockHours        = try c.decodeIfPresent(Double.self, forKey: .maxWallClockHours) ?? 336.0
    }
}

/// App-wide knobs.
struct GlobalSettings: Codable, Equatable {
    var notificationsEnabled = true
    var soundEnabled = true
    var completionShellCommand = ""          // optional command run when any job finishes

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notificationsEnabled    = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        soundEnabled            = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? true
        completionShellCommand  = try c.decodeIfPresent(String.self, forKey: .completionShellCommand) ?? ""
    }
}

// MARK: - Job state

/// The lifecycle state of a single watch job.
enum JobState: String, Codable {
    case idle            // created, not started
    case running         // a resume run is in flight
    case waiting         // limit hit; sleeping until reset
    case paused          // user paused the job
    case needsAttention  // stopped at a natural pause and auto-continue is off / capped
    case done            // completion token observed
    case error           // errored out (after retries) or hit a safety cap
    case stopped         // user stopped it

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .running: return "Running"
        case .waiting: return "Waiting for reset"
        case .paused: return "Paused"
        case .needsAttention: return "Needs attention"
        case .done: return "Done"
        case .error: return "Error"
        case .stopped: return "Stopped"
        }
    }

    var symbol: String {
        switch self {
        case .idle: return "circle"
        case .running: return "arrow.triangle.2.circlepath"
        case .waiting: return "clock"
        case .paused: return "pause.circle"
        case .needsAttention: return "exclamationmark.bubble"
        case .done: return "checkmark.circle.fill"
        case .error: return "xmark.octagon.fill"
        case .stopped: return "stop.circle"
        }
    }

    var color: Color {
        switch self {
        case .idle, .stopped: return .secondary
        case .running: return .blue
        case .waiting: return .orange
        case .paused: return .yellow
        case .needsAttention: return .orange
        case .done: return .green
        case .error: return .red
        }
    }
}

// MARK: - Outcome of a single resume run

/// What one `claude -p --resume` invocation told us.
enum RunOutcome {
    case done(resultText: String)
    case limited(resetDate: Date?, rawMessage: String)
    case paused(resultText: String)
    case error(message: String)
}

// MARK: - SessionInfo (chat picker rows)

/// A discoverable Claude Code session on disk. Built by SessionScanner.
struct SessionInfo: Identifiable, Hashable {
    var id: String { sessionId }
    let sessionId: String
    let transcriptPath: String   // …/<slug>/<session-id>.jsonl
    let projectDir: String       // …/<slug>
    let projectName: String      // last path component of cwd (real, from transcript)
    let cwd: String              // real working directory, read from the transcript
    let summary: String          // auto-summary or first user prompt
    let lastModified: Date
    let messageCount: Int
}

// MARK: - WatchJob (persisted, observable)

/// One independent "watch job": the app will only ever resume this one session.
final class WatchJob: ObservableObject, Identifiable, Codable {
    let id: UUID
    let sessionId: String
    let cwd: String
    let projectName: String
    let transcriptPath: String

    @Published var summary: String
    @Published var settings: JobSettings

    // Runtime / persisted progress
    @Published var state: JobState
    @Published var lastMessage: String
    @Published var lastActivity: Date?
    @Published var nextRetryDate: Date?
    @Published var runCount: Int
    @Published var consecutiveNudges: Int
    @Published var errorCount: Int
    @Published var startedAt: Date?
    @Published var lastStdout: String

    /// True while the state-machine loop is actually running. Not persisted.
    @Published var isActive: Bool = false

    init(session: SessionInfo, settings: JobSettings = JobSettings()) {
        self.id = UUID()
        self.sessionId = session.sessionId
        self.cwd = session.cwd
        self.projectName = session.projectName
        self.transcriptPath = session.transcriptPath
        self.summary = session.summary
        self.settings = settings
        self.state = .idle
        self.lastMessage = ""
        self.lastActivity = nil
        self.nextRetryDate = nil
        self.runCount = 0
        self.consecutiveNudges = 0
        self.errorCount = 0
        self.startedAt = nil
        self.lastStdout = ""
    }

    // MARK: Codable (manual; @Published needs it, and we decode defensively)

    enum CodingKeys: String, CodingKey {
        case id, sessionId, cwd, projectName, transcriptPath, summary, settings
        case state, lastMessage, lastActivity, nextRetryDate, runCount
        case consecutiveNudges, errorCount, startedAt, lastStdout
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        cwd = try c.decode(String.self, forKey: .cwd)
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? URL(fileURLWithPath: cwd).lastPathComponent
        transcriptPath = try c.decodeIfPresent(String.self, forKey: .transcriptPath) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        settings = try c.decodeIfPresent(JobSettings.self, forKey: .settings) ?? JobSettings()
        state = try c.decodeIfPresent(JobState.self, forKey: .state) ?? .idle
        lastMessage = try c.decodeIfPresent(String.self, forKey: .lastMessage) ?? ""
        lastActivity = try c.decodeIfPresent(Date.self, forKey: .lastActivity)
        nextRetryDate = try c.decodeIfPresent(Date.self, forKey: .nextRetryDate)
        runCount = try c.decodeIfPresent(Int.self, forKey: .runCount) ?? 0
        consecutiveNudges = try c.decodeIfPresent(Int.self, forKey: .consecutiveNudges) ?? 0
        errorCount = try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        lastStdout = try c.decodeIfPresent(String.self, forKey: .lastStdout) ?? ""
        isActive = false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(sessionId, forKey: .sessionId)
        try c.encode(cwd, forKey: .cwd)
        try c.encode(projectName, forKey: .projectName)
        try c.encode(transcriptPath, forKey: .transcriptPath)
        try c.encode(summary, forKey: .summary)
        try c.encode(settings, forKey: .settings)
        try c.encode(state, forKey: .state)
        try c.encode(lastMessage, forKey: .lastMessage)
        try c.encodeIfPresent(lastActivity, forKey: .lastActivity)
        try c.encodeIfPresent(nextRetryDate, forKey: .nextRetryDate)
        try c.encode(runCount, forKey: .runCount)
        try c.encode(consecutiveNudges, forKey: .consecutiveNudges)
        try c.encode(errorCount, forKey: .errorCount)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encode(lastStdout, forKey: .lastStdout)
    }
}
