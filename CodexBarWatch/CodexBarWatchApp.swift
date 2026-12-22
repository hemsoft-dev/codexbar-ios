import SwiftUI
import WatchConnectivity

@main
struct CodexBarWatchApp: App {
    @MainActor private static var sharedProductionStore: WatchDashboardStore?

    private let screenshotScene: WatchAppStoreScreenshotScene?
    private let dashboardStore: WatchDashboardStore?

    init() {
        let scene = WatchAppStoreScreenshotScene.current()
        screenshotScene = scene
        // In screenshot mode, avoid constructing WatchDashboardStore so fixture launches never touch
        // standard defaults, the App Group complication store, or WidgetCenter.
        guard scene == nil else {
            dashboardStore = nil
            return
        }
        // Eagerly construct and activate WatchConnectivity during app launch so background complication
        // wakes receive deliveries even when WindowGroup's foreground view is never mounted.
        if let existing = Self.sharedProductionStore {
            dashboardStore = existing
        } else {
            let created = WatchDashboardStore(session: WCSession.isSupported() ? .default : nil)
            Self.sharedProductionStore = created
            dashboardStore = created
        }
    }

    var body: some Scene {
        WindowGroup {
            if let screenshotScene {
                WatchDashboardView(state: screenshotScene.state)
                    .task {
                        let settleNanoseconds = UInt64(
                            WatchAppStoreScreenshotScene.settleDelay * 1_000_000_000
                        )
                        try? await Task.sleep(nanoseconds: settleNanoseconds)
                        screenshotScene.markReady()
                    }
            } else if let dashboardStore {
                ProductionWatchDashboardRoot(dashboardStore: dashboardStore)
            }
        }
        .backgroundTask(.watchConnectivity) {
            guard let dashboardStore else { return }
            await dashboardStore.handleBackgroundWatchConnectivityRefresh()
        }
    }
}

private struct ProductionWatchDashboardRoot: View {
    @ObservedObject var dashboardStore: WatchDashboardStore
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            WatchDashboardView(state: dashboardStore.state(at: context.date))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                dashboardStore.reevaluateAccess()
            }
        }
    }
}
