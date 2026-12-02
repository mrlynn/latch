import SwiftUI

@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

struct ProbeView: View {
    @State private var steps: [Probe.Step] = []

    var body: some View {
        List {
            ForEach(steps) { step in
                VStack(alignment: .leading) {
                    Label(step.name, systemImage: step.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(step.passed ? .green : .red)
                    Text(step.detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("Run again") { steps = Probe.run() }
        }
        .onAppear { steps = Probe.run() }
    }
}
