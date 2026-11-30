import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class LogModel: ObservableObject {
    /// Newest first.
    @Published private(set) var events: [LogEvent] = []
    @Published private(set) var integrity: LogIntegrity?
    @Published var filter = LogFilter()
    @Published var selection: LogEvent.ID?
    @Published var message: String?

    private let log: ActivityLog
    private var observer: NSObjectProtocol?
    private var isLoading = false
    private var needsReload = false

    /// Tests and previews pass entries; otherwise they come from the log.
    init(events: [LogEvent]? = nil, integrity: LogIntegrity? = nil, log: ActivityLog = .shared) {
        self.log = log
        if let events {
            self.events = events.reversed()
            self.integrity = integrity
            return
        }
        observer = NotificationCenter.default.addObserver(
            forName: ActivityLog.didChange, object: nil, queue: .main
        ) { [weak self] _ in self?.reload() }
        reload()
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var shown: [LogEvent] { filter.apply(events) }
    var selected: LogEvent? { events.first { $0.id == selection } }

    func reload() {
        guard !isLoading else {
            needsReload = true
            return
        }
        isLoading = true
        log.load { [weak self] events, integrity in
            guard let self else { return }
            // Unchanged values would still redraw the window.
            let newest = Array(events.reversed())
            if self.events != newest { self.events = newest }
            if self.integrity != integrity { self.integrity = integrity }
            self.isLoading = false
            if self.needsReload {
                self.needsReload = false
                self.reload()
            }
        }
    }

    func export(_ type: UTType) {
        let chosen = Array(shown.reversed())
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "Latch activity"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = type == .json ? try LogExport.json(chosen) : LogExport.csv(chosen)
            try data.write(to: url, options: .atomic)
            log.record(.logExported, ["entries": String(chosen.count), "file": url.lastPathComponent])
        } catch {
            message = "Could not export: \(error.localizedDescription)"
        }
    }

    func clear() {
        guard !PINStore.hasPIN() || PINPrompt.confirm(
            title: "Clear the activity log?",
            info: "Every entry will be deleted. This cannot be undone. Photos are kept. Enter your PIN.",
            button: "Clear", context: "activity-log"
        ) else { return }
        log.clear { [weak self] ok in
            if !ok { self?.message = "Could not clear the log." }
        }
    }
}

struct LogView: View {
    @ObservedObject var model: LogModel

    var body: some View {
        VStack(spacing: 0) {
            IntegrityBar(integrity: model.integrity)
            filterBar
            Divider()
            HSplitView {
                table.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                LogDetail(event: model.selected)
                    .frame(minWidth: 240, idealWidth: 260, maxWidth: 400, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 400)
        .alert("Activity log", isPresented: Binding(
            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            Picker("Category", selection: $model.filter.category) {
                Text("All").tag(LogKind.Category?.none)
                ForEach(LogKind.Category.allCases) { Text($0.rawValue).tag(Optional($0)) }
            }
            .fixedSize()
            Picker("Period", selection: $model.filter.period) {
                ForEach(LogFilter.Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            Toggle("Warnings only", isOn: $model.filter.warningsOnly)
            TextField("Search", text: $model.filter.search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 100)
        }
        .padding(10)
    }

    private var table: some View {
        Table(model.shown, selection: $model.selection) {
            TableColumn("Time") { event in
                Text(event.date, format: .dateTime.year().month().day().hour().minute().second())
                    .monospacedDigit()
            }
            .width(min: 150, ideal: 175)
            TableColumn("Event") { event in
                Label(event.title, systemImage: event.symbol)
                    .foregroundColor(event.severity == .warning ? .red : .primary)
            }
            .width(min: 140, ideal: 190)
            TableColumn("Name") { Text($0.name) }
                .width(min: 60, ideal: 100)
            TableColumn("Details") { Text($0.detailText).foregroundColor(.secondary) }
        }
    }

    private var footer: some View {
        HStack {
            Text(model.shown.count == model.events.count
                 ? "\(model.events.count) entries" : "\(model.shown.count) of \(model.events.count) entries")
                .foregroundColor(.secondary)
            Spacer()
            Menu("Export") {
                Button("CSV…") { model.export(.commaSeparatedText) }
                Button("JSON…") { model.export(.json) }
            }
            .fixedSize()
            .disabled(model.shown.isEmpty)
            Button("Clear…") { model.clear() }
                .disabled(model.events.isEmpty)
        }
        .padding(10)
    }
}

private struct IntegrityBar: View {
    let integrity: LogIntegrity?

    var body: some View {
        HStack {
            Image(systemName: symbol)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundColor(integrity?.isProblem == true ? .white : .secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(integrity?.isProblem == true ? Color.red : Color.clear)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch integrity {
        case nil: return "hourglass"
        case .intact: return "checkmark.shield"
        default: return "exclamationmark.shield"
        }
    }

    private var text: String {
        switch integrity {
        case nil: return "Checking the log…"
        case .intact: return "Verified: no entry has been changed or removed outside Latch."
        case .altered(let seq): return "The log was changed outside Latch. Entries from number \(seq) on cannot be trusted."
        case .truncated(let last, let expected):
            return "Entries are missing from the end: \(last + 1) to \(expected)."
        case .missingStart: return "Entries are missing from the beginning."
        case .unverifiable: return "The log cannot be verified: its key is missing or the Keychain cannot be read."
        }
    }
}

private struct LogDetail: View {
    let event: LogEvent?

    var body: some View {
        if let event {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label(event.title, systemImage: event.symbol).font(.headline)
                    if let photo = event.photo { LogPhoto(url: photo).id(photo) }
                    row("Time", event.date.formatted(date: .complete, time: .standard))
                    row("Category", event.logKind?.category.rawValue ?? "")
                    row("Name", event.name)
                    row("Identifier", event.subject)
                    ForEach(event.detail.sorted { $0.key < $1.key }, id: \.key) { key, value in
                        row(key.prefix(1).uppercased() + key.dropFirst(), value)
                    }
                    row("Entry", "\(event.seq)")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        } else {
            Text("Select an entry")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: String) -> some View {
        if !value.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption).foregroundColor(.secondary)
                Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LogPhoto: View {
    let url: URL

    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .cornerRadius(8)
                .accessibilityLabel("Photo taken by Latch")
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } else {
            Label("The photo has been deleted or moved.", systemImage: "photo")
                .foregroundColor(.secondary)
        }
    }
}

private extension LogEvent {
    var symbol: String {
        switch logKind {
        case .unlocked: return "lock.open"
        case .photoTaken, .photoFailed: return "camera"
        case .sessionsEnded, .lockedAll: return "lock"
        default: break
        }
        switch logKind?.category {
        case .access: return "app.badge"
        case .failures: return "exclamationmark.triangle"
        case .photos: return "camera"
        case .devices: return "iphone"
        case .alerts: return "bell"
        case .settings: return "gearshape"
        case .latch: return "lock.shield"
        case .log: return "doc.text"
        case nil: return "questionmark.circle"
        }
    }
}
