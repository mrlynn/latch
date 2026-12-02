import SwiftUI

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
    let mac: WatchMac
    private static let interval: Duration = .seconds(15)

    var body: some View {
        List {
            if let problem = model.problems[mac.id] {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let status = model.statuses[mac.id] {
                let exposed = status.apps.filter(\.isExposed).count
                Section {
                    ForEach(status.sortedApps) { app in
                        Label(app.name, systemImage: app.isExposed ? "lock.open.fill" : "lock.fill")
                            .foregroundStyle(app.isExposed ? .orange : .primary)
                    }
                } header: {
                    Text(exposed == 0 ? "All locked" : "\(exposed) open")
                } footer: {
                    Text("As of \(status.date.formatted(date: .omitted, time: .shortened))")
                }
            } else if model.problems[mac.id] == nil {
                Text("No list from this Mac yet. Turn on “Allow locking from iPhone” in Latch Settings on the Mac.")
                    .font(.footnote)
            }
            Section {
                if model.canLock(mac) {
                    Label("This watch can lock \(mac.name)", systemImage: "checkmark.circle")
                        .font(.footnote)
                } else {
                    Text("To lock from this watch: in Latch on the Mac, choose Add iPhone, and scan the code with Latch Remote.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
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
    }
}
