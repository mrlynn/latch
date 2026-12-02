import SwiftUI
import WatchKit

struct MacListView: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        Group {
            if model.macs.isEmpty {
                ScrollView {
                    Text(model.hasHeardFromPhone
                         ? "No Macs. Add one in Latch Remote on your iPhone."
                         : "Open Latch Remote on your iPhone to see your Macs here.")
                        .multilineTextAlignment(.center)
                }
            } else if model.macs.count == 1, let mac = model.macs.first {
                MacStatusView(model: model, mac: mac)
            } else {
                List(model.macs) { mac in
                    NavigationLink(mac.name) { MacStatusView(model: model, mac: mac) }
                }
            }
        }
        .navigationTitle("Latch")
    }
}

struct MacStatusView: View {
    @ObservedObject var model: WatchModel
    @ObservedObject private var lock = RemoteLockModel.shared
    let mac: WatchMac
    private static let interval: Duration = .seconds(15)

    init(model: WatchModel, mac: WatchMac) {
        (self.model, self.mac) = (model, mac)
    }

    private var lockAll: RemoteLockModel.Target { .init(macID: mac.id) }

    var body: some View {
        List {
            if model.canLock(mac) {
                Section {
                    Button { lock.lock(lockAll, mac) } label: {
                        Label("Lock All", systemImage: "lock.fill").frame(maxWidth: .infinity)
                    }
                    .tint(.orange)
                    .disabled(lock.states[lockAll]?.isWorking == true)
                    if let state = lock.states[lockAll] { StateLabel(state: state) }
                }
            }
            if let problem = model.problems[mac.id] {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let status = model.statuses[mac.id] {
                let exposed = status.apps.filter(\.isExposed).count
                Section {
                    ForEach(status.sortedApps) { app in appRow(app) }
                } header: {
                    Text(exposed == 0 ? "All locked" : "\(exposed) open")
                } footer: {
                    Text("As of \(status.date.formatted(date: .omitted, time: .shortened))")
                }
            } else if model.problems[mac.id] == nil {
                Text("No list from this Mac yet. Turn on “Allow locking from iPhone” in Latch Settings on the Mac.")
                    .font(.footnote)
            }
            if !model.canLock(mac) {
                Text("To lock from this watch: in Latch on the Mac, choose Add iPhone, and scan the code with Latch Remote.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(mac.name)
        // Only while on screen: cancelled when it goes away.
        .task(id: mac.id) {
            while !Task.isCancelled {
                await model.refresh(mac)
                try? await Task.sleep(for: Self.interval)
            }
        }
        .onChange(of: lock.states) { old, new in
            for (target, state) in new where target.macID == mac.id && old[target] != state {
                answered(state)
            }
        }
    }

    @ViewBuilder
    private func appRow(_ app: RemoteStatus.App) -> some View {
        let target = RemoteLockModel.Target(macID: mac.id, appID: app.id)
        let state = lock.states[target]
        if app.isExposed, model.canLock(mac) {
            Button { lock.lock(target, mac) } label: {
                VStack(alignment: .leading) {
                    Label(app.name, systemImage: "lock.open.fill").foregroundStyle(.orange)
                    if let state { StateLabel(state: state) } else {
                        Text("Tap to lock").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(state?.isWorking == true)
        } else {
            VStack(alignment: .leading) {
                Label(app.name, systemImage: app.isExposed ? "lock.open.fill" : "lock.fill")
                    .foregroundStyle(app.isExposed ? .orange : .primary)
                if let state { StateLabel(state: state) }
            }
        }
    }

    /// A tap on the wrist for the answer, and the new list.
    private func answered(_ state: RemoteLockModel.State) {
        if state.isDone {
            WKInterfaceDevice.current().play(.success)
            Task { await model.refresh(mac) }
        } else if state.isError {
            WKInterfaceDevice.current().play(.failure)
        }
    }
}

private struct StateLabel: View {
    let state: RemoteLockModel.State

    var body: some View {
        Label(state.text, systemImage: state.icon)
            .font(.footnote)
            .foregroundStyle(state.isError ? .red : state.isDone ? .green : .secondary)
    }
}
