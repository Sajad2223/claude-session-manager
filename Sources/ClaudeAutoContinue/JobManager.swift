import Foundation
import SwiftUI
import AppKit

/// Owns all watch jobs and runs each one's independent state machine.
@MainActor
final class JobManager: ObservableObject {
    static let shared = JobManager()

    @Published var jobs: [WatchJob] = []
    @Published var globalSettings = GlobalSettings()
    @Published var isScanning = false
    @Published var scannedSessions: [SessionInfo] = []

    private var loops: [UUID: Task<Void, Never>] = [:]
    private var processes: [UUID: Process] = [:]

    private let maxErrorRetries = 5

    // MARK: lifecycle

    func bootstrap() {
        globalSettings = Persistence.loadSettings()
        jobs = Persistence.loadJobs()
        // Resume any job that was actively working when we last quit. Jobs that were
        // paused / done / stopped / needs-attention stay put until the user acts.
        for job in jobs where job.state == .running || job.state == .waiting {
            start(job)
        }
    }

    func persist() {
        Persistence.saveJobs(jobs)
        Persistence.saveSettings(globalSettings)
    }

    // MARK: job creation / removal

    /// Create a watch job for a picked session (skips duplicates of the same session id).
    @discardableResult
    func addJob(for session: SessionInfo, settings: JobSettings = JobSettings(), autostart: Bool = true) -> WatchJob? {
        if jobs.contains(where: { $0.sessionId == session.sessionId }) { return nil }
        let job = WatchJob(session: session, settings: settings)
        jobs.append(job)
        persist()
        if autostart { start(job) }
        return job
    }

    func removeJob(_ job: WatchJob) {
        stop(job)
        jobs.removeAll { $0.id == job.id }
        persist()
    }

    func job(withID id: UUID) -> WatchJob? { jobs.first { $0.id == id } }

    // MARK: controls

    func start(_ job: WatchJob) {
        guard loops[job.id] == nil else { return }   // already running
        job.isActive = true
        let id = job.id
        loops[id] = Task { [weak self] in
            await self?.runLoop(job)
            await MainActor.run { self?.loops[id] = nil; job.isActive = false }
        }
    }

    /// Pause: stop the loop but remember we were going, so Resume continues.
    func pause(_ job: WatchJob) {
        cancelLoop(job)
        job.state = .paused
        job.nextRetryDate = nil
        persist()
    }

    func resume(_ job: WatchJob) {
        job.errorCount = 0
        start(job)
    }

    /// Stop: terminate everything for this job.
    func stop(_ job: WatchJob) {
        cancelLoop(job)
        job.state = .stopped
        job.nextRetryDate = nil
        persist()
    }

    private func cancelLoop(_ job: WatchJob) {
        loops[job.id]?.cancel()
        loops[job.id] = nil
        processes[job.id]?.terminate()
        processes[job.id] = nil
        job.isActive = false
    }

    /// One-shot test resume ("Run Continue now"). Does NOT start the loop.
    func runOnce(_ job: WatchJob) {
        guard loops[job.id] == nil else { return }
        let id = job.id
        loops[id] = Task { [weak self] in
            guard let self else { return }
            await MainActor.run { job.isActive = true; job.state = .running }
            let outcome = await self.invoke(job, prompt: kNudgePrompt)
            await MainActor.run {
                self.apply(testOutcome: outcome, to: job)
                self.loops[id] = nil
                job.isActive = false
            }
        }
    }

    // MARK: the state machine

    private func runLoop(_ job: WatchJob) async {
        if job.startedAt == nil { job.startedAt = Date() }
        // First resume of a fresh run uses the (task-aware) resume prompt; after a limit
        // we also use it. Natural-pause nudges use "Continue".
        var prompt = job.settings.resumePrompt

        while !Task.isCancelled {
            // Hard safety caps.
            if job.runCount >= job.settings.maxTotalRuns {
                finish(job, state: .error, message: "Safety cap reached: \(job.settings.maxTotalRuns) total runs.")
                notify(job, title: "Claude AutoContinue — stopped", body: "\(job.projectName): hit the total-runs safety cap.")
                return
            }
            if let started = job.startedAt,
               Date().timeIntervalSince(started) > job.settings.maxWallClockHours * 3600 {
                finish(job, state: .error, message: "Safety cap reached: \(Int(job.settings.maxWallClockHours))h wall-clock.")
                notify(job, title: "Claude AutoContinue — stopped", body: "\(job.projectName): hit the wall-clock safety cap.")
                return
            }

            job.state = .running
            job.lastActivity = Date()
            persist()
            notify(job, title: "Claude AutoContinue — resuming", body: "\(job.projectName): sending a resume.")

            let outcome = await invoke(job, prompt: prompt)
            if Task.isCancelled { return }

            switch outcome {
            case .limited(let resetDate, let raw):
                job.consecutiveNudges = 0          // real work was happening; reset nudge counter
                let buffer = TimeInterval(job.settings.postResetBufferSeconds)
                let wake: Date
                if let resetDate {
                    wake = resetDate.addingTimeInterval(buffer)
                } else {
                    wake = Date().addingTimeInterval(15 * 60)   // couldn't parse → recheck in 15 min
                }
                job.state = .waiting
                job.nextRetryDate = wake
                job.lastMessage = raw.isEmpty ? "Usage limit reached." : raw
                persist()
                notify(job, title: "Claude AutoContinue — limit hit",
                       body: "\(job.projectName): waiting until \(Self.timeString(wake)) to resume.")
                await sleep(until: wake)
                prompt = job.settings.resumePrompt  // resume the task after the window resets
                continue

            case .done(let text):
                job.lastMessage = Self.tail(text)
                finish(job, state: .done, message: job.lastMessage)
                notify(job, title: "Claude AutoContinue — done ✅",
                       body: "\(job.projectName): the task reported it is complete.")
                runCompletionCommand(for: job)
                return

            case .paused(let text):
                if job.settings.autoContinueAcrossPauses && job.consecutiveNudges < job.settings.maxConsecutiveNudges {
                    job.consecutiveNudges += 1
                    job.lastMessage = "Natural pause — nudging (\(job.consecutiveNudges)/\(job.settings.maxConsecutiveNudges))."
                    prompt = kNudgePrompt
                    persist()
                    continue
                } else {
                    job.lastMessage = Self.tail(text)
                    finish(job, state: .needsAttention, message: job.lastMessage)
                    let reason = job.settings.autoContinueAcrossPauses
                        ? "hit the \(job.settings.maxConsecutiveNudges)-nudge cap"
                        : "auto-continue is off"
                    notify(job, title: "Claude AutoContinue — needs attention",
                           body: "\(job.projectName): paused (\(reason)).")
                    return
                }

            case .error(let msg):
                job.errorCount += 1
                job.lastMessage = msg
                persist()
                if job.errorCount <= maxErrorRetries {
                    let backoff = min(pow(2.0, Double(job.errorCount - 1)) * 30.0, 900.0)
                    job.state = .error
                    job.nextRetryDate = Date().addingTimeInterval(backoff)
                    persist()
                    notify(job, title: "Claude AutoContinue — error (will retry)",
                           body: "\(job.projectName): \(Self.tail(msg, 100))")
                    await sleep(until: Date().addingTimeInterval(backoff))
                    continue
                } else {
                    finish(job, state: .error, message: msg)
                    notify(job, title: "Claude AutoContinue — error",
                           body: "\(job.projectName): giving up after \(maxErrorRetries) retries.")
                    return
                }
            }
        }
    }

    /// Run one invocation, registering the Process so Stop can kill it.
    private func invoke(_ job: WatchJob, prompt: String) async -> RunOutcome {
        job.runCount += 1
        let id = job.id
        let raw = await ClaudeRunner.runResume(
            sessionId: job.sessionId,
            cwd: job.cwd,
            prompt: prompt,
            skipPermissions: job.settings.skipPermissions,
            onLaunch: { proc in Task { @MainActor in self.processes[id] = proc } }
        )
        processes[id] = nil
        // Keep a trimmed copy of stdout for the log viewer.
        job.lastStdout = Self.cap(raw.stdout.isEmpty ? raw.stderr : raw.stdout, 20_000)
        return ClaudeRunner.classify(raw, completionToken: job.settings.completionToken)
    }

    private func apply(testOutcome outcome: RunOutcome, to job: WatchJob) {
        job.lastActivity = Date()
        switch outcome {
        case .done(let t): job.state = .done; job.lastMessage = Self.tail(t)
        case .limited(let d, let raw):
            job.state = .waiting
            job.nextRetryDate = d
            job.lastMessage = raw.isEmpty ? "Usage limit reached." : raw
        case .paused(let t): job.state = .needsAttention; job.lastMessage = Self.tail(t)
        case .error(let m): job.state = .error; job.lastMessage = m
        }
        persist()
        notify(job, title: "Claude AutoContinue — test run", body: "\(job.projectName): \(job.state.label).")
    }

    private func finish(_ job: WatchJob, state: JobState, message: String) {
        job.state = state
        job.lastMessage = message
        job.lastActivity = Date()
        job.nextRetryDate = nil
        persist()
    }

    // MARK: cancellable sleep

    /// Sleep until `date`, in short slices so Stop/Pause stays responsive.
    private func sleep(until date: Date) async {
        while !Task.isCancelled {
            let remaining = date.timeIntervalSinceNow
            if remaining <= 0 { return }
            let slice = min(remaining, 30)
            try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
    }

    // MARK: notifications + completion command

    private func notify(_ job: WatchJob, title: String, body: String) {
        Notifier.shared.post(title: title, body: body, settings: globalSettings)
    }

    private func runCompletionCommand(for job: WatchJob) {
        let cmd = globalSettings.completionShellCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        // Copy out plain values so the background closure doesn't capture the model object.
        let sessionId = job.sessionId, cwd = job.cwd, project = job.projectName
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", cmd]
            var env = ProcessInfo.processInfo.environment
            env["CLAUDE_AC_SESSION"] = sessionId
            env["CLAUDE_AC_CWD"] = cwd
            env["CLAUDE_AC_PROJECT"] = project
            proc.environment = env
            try? proc.run()
        }
    }

    // MARK: overall badge state

    /// The single symbol shown in the menu bar, reflecting the most "important" job.
    var overallSymbol: String {
        if jobs.contains(where: { $0.state == .error || $0.state == .needsAttention }) {
            return "exclamationmark.triangle.fill"
        }
        if jobs.contains(where: { $0.state == .running }) { return "arrow.triangle.2.circlepath" }
        if jobs.contains(where: { $0.state == .waiting }) { return "clock" }
        if !jobs.isEmpty, jobs.allSatisfy({ $0.state == .done }) { return "checkmark.circle" }
        return "bolt.horizontal.circle"
    }

    // MARK: scanning (for the picker)

    func rescanSessions() {
        isScanning = true
        Task.detached(priority: .userInitiated) {
            let results = SessionScanner.scanAll()
            await MainActor.run {
                self.scannedSessions = results
                self.isScanning = false
            }
        }
    }

    // MARK: formatting helpers

    static func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        // Same-day vs multi-day waits get appropriately detailed strings.
        if Calendar.current.isDateInToday(date) {
            f.dateFormat = "h:mm a"
        } else {
            f.dateFormat = "EEE MMM d, h:mm a"
        }
        return f.string(from: date)
    }

    static func tail(_ s: String, _ n: Int = 240) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? "…" + String(t.suffix(n)) : t
    }

    static func cap(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.suffix(n)) : s
    }
}
