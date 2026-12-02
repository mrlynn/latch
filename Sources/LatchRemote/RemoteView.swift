import SwiftUI

struct RemoteView: View {
    @ObservedObject var model: RemoteModel
    @ObservedObject var alerts: AlertsModel
    @ObservedObject var lock: RemoteLockModel
    @State private var isScanning = false

    var body: some View {
        NavigationStack {
            List {
                if let notice = model.notice {
                    Section {
                        Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(notice.isError ? Color.red : Color.green)
                    }
                }
                ForEach(model.macs) { mac in
                    LockSection(mac: mac, lock: lock)
                }
                Section {
                    Button { isScanning = true } label: {
                        Label("Scan Code", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text(model.macs.isEmpty
                         ? "On your Mac, open Latch Settings, choose Add iPhone, then scan the code."
                         : "On your Mac, choose Use iPhone in the Latch prompt, then scan the code.")
                }
                Section {
                    NavigationLink {
                        AlertsView(model: alerts)
                    } label: {
                        Label("Alerts", systemImage: "bell")
                            .badge(alerts.isEnabled ? "On" : "Off")
                    }
                }
                if !model.macs.isEmpty {
                    Section("Macs") {
                        ForEach(model.macs) { mac in
                            Label(mac.name, systemImage: "desktopcomputer")
                        }
                        .onDelete { offsets in offsets.map { model.macs[$0] }.forEach(model.remove) }
                    }
                }
            }
            .navigationTitle("Latch Remote")
        }
        .sheet(isPresented: $isScanning) {
            ScannerSheet { text in
                isScanning = false
                // After the sheet is gone, so the confirmation can appear.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.scanned(text) }
            }
        }
        .sheet(isPresented: Binding(
            get: { model.pending != nil && !isScanning },
            set: { if !$0 { model.cancel() } }
        )) {
            if let pending = model.pending {
                ConfirmView(pending: pending, isBusy: model.isBusy, confirm: model.confirm, cancel: model.cancel)
                    .interactiveDismissDisabled(model.isBusy)
                    .presentationDetents([.medium])
            }
        }
    }
}

private struct LockSection: View {
    let mac: PairedMac
    @ObservedObject var lock: RemoteLockModel

    var body: some View {
        let target = RemoteLockModel.Target(macID: mac.id)
        let state = lock.states[target]
        Section {
            Button { lock.lock(target, mac) } label: {
                HStack {
                    Label("Lock All Apps", systemImage: "lock")
                    Spacer()
                    if state?.isWorking == true { ProgressView() }
                }
            }
            .disabled(mac.lockKeyBlob == nil || state?.isWorking == true)
            if let state { LockStateLabel(state: state) }
            if mac.lockKeyBlob != nil {
                NavigationLink {
                    AppsView(mac: mac, lock: lock)
                } label: {
                    Label("Lock One App", systemImage: "square.grid.2x2")
                }
            }
        } header: {
            Text(mac.name)
        } footer: {
            if mac.lockKeyBlob == nil {
                Text("To lock this Mac from here, update Latch on it, then add this iPhone again.")
            }
        }
    }
}

struct LockStateLabel: View {
    let state: RemoteLockModel.State

    var body: some View {
        Label(state.text, systemImage: state.icon)
            .foregroundStyle(state.isError ? Color.red : state.isDone ? Color.green : Color.secondary)
    }
}

/// The apps the Mac last said it protects.
private struct AppsView: View {
    let mac: PairedMac
    @ObservedObject var lock: RemoteLockModel

    var body: some View {
        List {
            if let status = lock.statuses[mac.id] {
                Section {
                    ForEach(status.apps) { app in row(app) }
                    if status.apps.isEmpty { Text("No apps are locked by Latch.").foregroundStyle(.secondary) }
                } footer: {
                    Text("As of \(status.date.formatted(date: .abbreviated, time: .standard)). The Mac sends changes while it is awake and online.")
                }
            } else {
                Text("No list from this Mac yet. It sends one when it is awake and online, if “Allow locking from iPhone” is on in its Latch Settings.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(mac.name)
        .refreshable { await lock.refresh(mac) }
        .task {
            while !Task.isCancelled {
                await lock.refresh(mac)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func row(_ app: RemoteStatus.App) -> some View {
        let target = RemoteLockModel.Target(macID: mac.id, appID: app.id)
        let state = lock.states[target]
        return VStack(alignment: .leading) {
            HStack {
                Image(systemName: app.isExposed ? "lock.open" : "lock")
                    .foregroundStyle(app.isExposed ? Color.orange : Color.secondary)
                    .accessibilityLabel(app.isExposed ? "Unlocked" : "Locked")
                Text(app.name)
                Spacer()
                if state?.isWorking == true {
                    ProgressView()
                } else {
                    // Offered for a locked one too: the list may be old.
                    Button("Lock") { lock.lock(target, mac) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Lock \(app.name)")
                }
            }
            if let state { LockStateLabel(state: state).font(.caption) }
        }
    }
}

private struct ConfirmView: View {
    let pending: RemoteModel.Pending
    let isBusy: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            Button(action: confirm) {
                Group {
                    if isBusy { ProgressView() } else { Text(button) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Cancel", action: cancel)
        }
        .disabled(isBusy)
        .padding(24)
    }

    private var icon: String {
        switch pending {
        case .pair: return "desktopcomputer"
        case .addWatch: return "applewatch"
        case .unlock: return "lock.open"
        }
    }
    private var button: String {
        switch pending {
        case .pair: return "Add Mac"
        case .addWatch: return "Add Apple Watch"
        case .unlock: return "Unlock"
        }
    }
    private var title: String {
        switch pending {
        case .pair(let offer): return "Add “\(offer.macName)”?"
        case .addWatch(_, let mac): return "Add your Apple Watch to “\(mac.name)”?"
        case .unlock(let offer, _): return "Unlock “\(offer.appName)”?"
        }
    }
    private var detail: String {
        switch pending {
        case .pair: return "This iPhone will be able to unlock apps on that Mac with Face ID."
        case .addWatch:
            return "Open Latch on your watch first. It will be able to lock apps on that Mac, never unlock them. To add this iPhone again instead, remove the Mac here first."
        case .unlock(_, let mac): return "On \(mac.name). Only continue if you are at that Mac."
        }
    }
}
