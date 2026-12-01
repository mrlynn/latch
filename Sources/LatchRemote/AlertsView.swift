import SwiftUI

struct AlertsView: View {
    @ObservedObject var model: AlertsModel

    var body: some View {
        List {
            Section {
                Toggle("Alert this iPhone", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                    .disabled(model.isBusy)
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            } footer: {
                Text("Choose when in Latch Settings on your Mac. Both devices need the same iCloud account. Alerts arrive anywhere, as long as both are online.")
            }
            if model.isEnabled {
                Section("History") {
                    if model.alerts.isEmpty {
                        Text(model.isBusy ? "Loading…" : "No alerts yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.alerts) { alert in
                        NavigationLink {
                            AlertDetail(alert: alert, model: model)
                        } label: {
                            AlertRow(alert: alert, hasPhoto: model.photoIDs.contains(alert.id))
                        }
                    }
                    .onDelete { offsets in offsets.map { model.alerts[$0] }.forEach(model.delete) }
                }
            }
        }
        .navigationTitle("Alerts")
        .refreshable { model.refresh() }
        .onAppear { model.refresh() }
    }
}

private struct AlertRow: View {
    let alert: LatchAlert
    let hasPhoto: Bool

    var body: some View {
        HStack {
            Image(systemName: alert.kind == .failed ? "lock.trianglebadge.exclamationmark" : "eye")
                .foregroundStyle(alert.kind == .failed ? Color.red : Color.accentColor)
            VStack(alignment: .leading) {
                Text(alert.message)
                Text(alert.date, format: .dateTime.month().day().hour().minute().second())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if hasPhoto {
                Image(systemName: "camera").foregroundStyle(.secondary).accessibilityLabel("Has a photo")
            }
        }
    }
}

private struct AlertDetail: View {
    let alert: LatchAlert
    let model: AlertsModel
    @State private var image: UIImage?
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 16) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 12))
            } else if isLoading {
                ProgressView()
            } else {
                Text("No photo.").foregroundStyle(.secondary)
            }
            Text(alert.message).multilineTextAlignment(.center)
            Text(alert.date, format: .dateTime).foregroundStyle(.secondary)
            if let macID = alert.macID, let mac = MacStore.load()?.first(where: { $0.id == macID }) {
                if let appID = alert.appID {
                    AlertLockButton(title: "Lock \(alert.appName)", target: .init(macID: macID, appID: appID), mac: mac)
                }
                AlertLockButton(title: "Lock All Apps", target: .init(macID: macID), mac: mac)
            }
            Spacer()
        }
        .padding()
        .task {
            image = await model.photo(for: alert)
            isLoading = false
        }
    }
}

private struct AlertLockButton: View {
    let title: String
    let target: RemoteLockModel.Target
    let mac: PairedMac
    @ObservedObject private var lock = RemoteLockModel.shared

    var body: some View {
        let state = lock.states[target]
        VStack {
            Button { lock.lock(target, mac) } label: { Label(title, systemImage: "lock") }
                .buttonStyle(.bordered)
                .disabled(mac.lockKeyBlob == nil || state?.isWorking == true)
            if let state { LockStateLabel(state: state).font(.caption) }
        }
    }
}
