import SwiftUI
import WidgetKit

@main
struct TermAppWidgetsBundle: WidgetBundle {
    var body: some Widget {
        QuickConnectHostsWidget()
        ActiveAgentsWidget()
#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
        AgentLiveActivityWidget()
#endif
    }
}
