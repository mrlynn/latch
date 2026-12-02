import SwiftUI
import WidgetKit

/// A lock on the watch face that opens Latch. It shows nothing about the
/// Mac or its apps: others can see a watch face.
@main
struct LatchComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LatchLock", provider: Provider()) { _ in
            ComplicationView()
        }
        .configurationDisplayName("Latch")
        .description("Opens Latch, to lock apps on your Mac.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

private struct Entry: TimelineEntry {
    var date: Date
}

/// Never changes, so one entry for good.
private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

private struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label("Latch", systemImage: "lock.fill")
            case .accessoryCorner:
                Image(systemName: "lock.fill")
                    .font(.title2)
                    .widgetLabel("Latch")
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "lock.fill").font(.title2)
                }
            }
        }
        .containerBackground(.clear, for: .widget)
        .accessibilityLabel("Open Latch")
    }
}
