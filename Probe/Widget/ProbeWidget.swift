import SwiftUI
import WidgetKit

/// An extension, because those are signed on their own and can go wrong on their own.
@main
struct ProbeWidget: Widget {
    struct Entry: TimelineEntry {
        let date: Date
    }

    struct Provider: TimelineProvider {
        func placeholder(in _: Context) -> Entry { Entry(date: .now) }
        func getSnapshot(in _: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
        func getTimeline(in _: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [Entry(date: .now)], policy: .never))
        }
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "probe", provider: Provider()) { entry in
            VStack(alignment: .leading) {
                Label("Probe", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Extension works").font(.caption)
                Text(entry.date, style: .time).font(.caption)
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Probe")
        .supportedFamilies([.systemSmall])
    }
}
