import Foundation

/// Reads/writes job state and settings to Application Support so a relaunch resumes
/// correctly — including across multi-day weekly-limit waits.
enum Persistence {

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("ClaudeAutoContinue", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var jobsURL: URL { directory.appendingPathComponent("jobs.json") }
    static var settingsURL: URL { directory.appendingPathComponent("settings.json") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func loadJobs() -> [WatchJob] {
        guard let data = try? Data(contentsOf: jobsURL),
              let jobs = try? decoder.decode([WatchJob].self, from: data) else { return [] }
        return jobs
    }

    static func saveJobs(_ jobs: [WatchJob]) {
        guard let data = try? encoder.encode(jobs) else { return }
        try? data.write(to: jobsURL, options: .atomic)
    }

    static func loadSettings() -> GlobalSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let s = try? decoder.decode(GlobalSettings.self, from: data) else { return GlobalSettings() }
        return s
    }

    static func saveSettings(_ settings: GlobalSettings) {
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }
}
