import SwiftUI

/// Shows the last captured stdout for a job plus a live tail of the transcript so you
/// can peek at progress without opening the chat.
struct JobLogView: View {
    @EnvironmentObject var manager: JobManager
    let jobID: UUID?

    @State private var transcriptTail = ""
    @State private var tab = 0

    private var job: WatchJob? { jobID.flatMap { manager.job(withID: $0) } }

    var body: some View {
        if let job {
            VStack(alignment: .leading, spacing: 8) {
                header(job)
                Picker("", selection: $tab) {
                    Text("Last run output").tag(0)
                    Text("Transcript tail").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                ScrollView {
                    Text(tab == 0 ? (job.lastStdout.isEmpty ? "(nothing captured yet)" : job.lastStdout)
                                  : (transcriptTail.isEmpty ? "(press Refresh)" : transcriptTail))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(.quaternary.opacity(0.3))

                HStack {
                    Button("Refresh") { transcriptTail = loadTranscriptTail(job) }
                    Spacer()
                    Text(job.transcriptPath).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(12)
            .frame(minWidth: 560, minHeight: 420)
            .onAppear { transcriptTail = loadTranscriptTail(job) }
        } else {
            Text("This job no longer exists.")
                .foregroundStyle(.secondary)
                .frame(width: 480, height: 200)
        }
    }

    private func header(_ job: WatchJob) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(job.summary).font(.headline).lineLimit(2)
            HStack(spacing: 8) {
                Label(job.state.label, systemImage: job.state.symbol).foregroundStyle(job.state.color)
                if !job.lastMessage.isEmpty {
                    Text("· \(job.lastMessage)").foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .font(.caption)
        }
    }

    /// Read the last few assistant text blocks from the transcript for a quick peek.
    private func loadTranscriptTail(_ job: WatchJob, maxBlocks: Int = 6) -> String {
        let url = URL(fileURLWithPath: job.transcriptPath)
        guard let data = try? Data(contentsOf: url) else { return "(couldn't read transcript)" }
        let text = String(decoding: data, as: UTF8.self)
        var blocks: [String] = []
        for line in text.split(separator: "\n").suffix(400) {
            guard let d = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any] else { continue }
            if let arr = msg["content"] as? [[String: Any]] {
                for b in arr where (b["type"] as? String) == "text" {
                    if let t = b["text"] as? String, !t.isEmpty { blocks.append(t) }
                }
            }
        }
        let tail = blocks.suffix(maxBlocks).joined(separator: "\n\n— — —\n\n")
        return tail.isEmpty ? "(no assistant text found in the tail)" : tail
    }
}
