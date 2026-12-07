import SwiftUI

/// Scans ~/.claude/projects and lets you pick one or more sessions to watch.
struct ChatPickerView: View {
    @EnvironmentObject var manager: JobManager
    @Environment(\.dismiss) private var dismiss

    @State private var search = ""
    @State private var sort: SortOption = .lastModified
    @State private var selection = Set<String>()

    enum SortOption: String, CaseIterable, Identifiable {
        case lastModified = "Last modified"
        case project = "Project"
        case messages = "Message count"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 460)
        .onAppear { if manager.scannedSessions.isEmpty { manager.rescanSessions() } }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search summary, project, or path", text: $search)
                .textFieldStyle(.plain)
            Picker("Sort", selection: $sort) {
                ForEach(SortOption.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            Button { manager.rescanSessions() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("Rescan ~/.claude/projects")
        }
        .padding(10)
    }

    @ViewBuilder
    private var content: some View {
        if manager.isScanning && manager.scannedSessions.isEmpty {
            VStack { ProgressView("Scanning ~/.claude/projects…") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if grouped.isEmpty {
            Text("No sessions found.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                ForEach(grouped, id: \.project) { group in
                    Section(group.project) {
                        ForEach(group.sessions) { session in
                            SessionRowView(session: session,
                                           alreadyWatched: manager.jobs.contains { $0.sessionId == session.sessionId })
                                .tag(session.sessionId)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private var footer: some View {
        HStack {
            Text("\(manager.scannedSessions.count) sessions · \(selection.count) selected")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Close") { dismiss() }
            Button("Watch selected") {
                watchSelected()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(selection.isEmpty)
        }
        .padding(10)
    }

    // MARK: data shaping

    private var filtered: [SessionInfo] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return manager.scannedSessions }
        return manager.scannedSessions.filter {
            $0.summary.lowercased().contains(q)
            || $0.projectName.lowercased().contains(q)
            || $0.cwd.lowercased().contains(q)
        }
    }

    private struct Group { let project: String; let sessions: [SessionInfo] }

    private var grouped: [Group] {
        let items = filtered
        switch sort {
        case .lastModified:
            // Sort sessions inside each project by recency; order groups by their newest.
            return groupByProject(items.sorted { $0.lastModified > $1.lastModified })
        case .messages:
            return groupByProject(items.sorted { $0.messageCount > $1.messageCount })
        case .project:
            return groupByProject(items.sorted {
                $0.projectName.localizedCaseInsensitiveCompare($1.projectName) == .orderedAscending
            })
        }
    }

    private func groupByProject(_ items: [SessionInfo]) -> [Group] {
        var order: [String] = []
        var map: [String: [SessionInfo]] = [:]
        for s in items {
            if map[s.projectName] == nil { order.append(s.projectName) }
            map[s.projectName, default: []].append(s)
        }
        return order.map { Group(project: $0, sessions: map[$0] ?? []) }
    }

    private func watchSelected() {
        let chosen = manager.scannedSessions.filter { selection.contains($0.sessionId) }
        for session in chosen {
            manager.addJob(for: session)   // dupes are skipped inside addJob
        }
        selection.removeAll()
        dismiss()
    }
}

private struct SessionRowView: View {
    let session: SessionInfo
    let alreadyWatched: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.summary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Label(relative(session.lastModified), systemImage: "clock")
                    Label("\(session.messageCount) msgs", systemImage: "text.bubble")
                    Text(session.sessionId.prefix(8))
                        .monospaced()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if alreadyWatched {
                Label("Watching", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.green)
                    .help("Already being watched")
            }
        }
        .padding(.vertical, 2)
    }

    private func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }
}
