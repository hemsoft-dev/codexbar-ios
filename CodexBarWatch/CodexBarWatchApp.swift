import SwiftUI
import WatchConnectivity

@main
struct CodexBarWatchApp: App {
    @MainActor private static var sharedProductionStore: WatchDashboardStore?

    private let screenshotScene: WatchAppStoreScreenshotScene?
    @StateObject private var dashboardStore: WatchDashboardStore

    init() {
        let scene = WatchAppStoreScreenshotScene.current()
        screenshotScene = scene
        // Eagerly construct and activate WatchConnectivity during app launch so background complication
        // wakes receive deliveries even when WindowGroup's foreground view is never mounted.
        let store: WatchDashboardStore
        if scene == nil {
            if let existing = Self.sharedProductionStore {
                store = existing
            } else {
                let created = WatchDashboardStore(session: WCSession.isSupported() ? .default : nil)
                Self.sharedProductionStore = created
                store = created
            }
        } else {
            store = WatchDashboardStore(session: nil)
        }
        _dashboardStore = StateObject(wrappedValue: store)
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
            } else {
                ProductionWatchDashboardRoot(dashboardStore: dashboardStore)
            }
        }
        .backgroundTask(.watchConnectivity) {
            guard screenshotScene == nil else { return }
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
