import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ApexHRNSLive: WidgetBundle {
    var body: some Widget { RunActivityWidget() }
}

struct RunActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivity.self) { context in
            HStack {
                Text(context.state.state)
                Spacer()
                Text(context.state.count, format: .number)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text(context.state.state) }
                DynamicIslandExpandedRegion(.trailing) { Text(context.state.count, format: .number) }
            } compactLeading: {
                Text(context.state.state)
            } compactTrailing: {
                Text(context.state.count, format: .number)
            } minimal: {
                Text(context.state.count, format: .number)
            }
        }
    }
}
