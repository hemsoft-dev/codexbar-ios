#if DEBUG
import Foundation

enum AppStoreScreenshotScene: String {
    case freeOverview = "free-overview"
    case dashboardOverview = "dashboard-overview"
    case dashboardDark = "dashboard-dark"
    case grok
    case githubBilling = "github-billing"
    case widgetBuilder = "widget-builder"
    case accounts
    case alerts
    case providerCopilot = "provider-copilot"
    case history

    var hasProAccess: Bool { self != .freeOverview }
}

enum AppStoreScreenshotFixtureID {
    static let usageGroup = "app-store-screenshots.usage"
    static let balanceGroup = "app-store-screenshots.balances"
    static let codexAccount = "app-store-screenshots.codex"
    static let copilotAccount = "app-store-screenshots.copilot"
    static let githubBillingAccount = "app-store-screenshots.github-billing"
    static let claudeAccount = "app-store-screenshots.claude"
    static let grokAccount = "app-store-screenshots.grok"
    static let xSubscriptionAccount = "app-store-screenshots.x-subscription"
    static let cursorAccount = "app-store-screenshots.cursor"
    static let openRouterAccount = "app-store-screenshots.openrouter"
    static let openCodeZenAccount = "app-store-screenshots.opencodzen"
    static let moonshotAccount = "app-store-screenshots.moonshot"
}

struct AppStoreScreenshotConfiguration {
    static let readyFileName = "app-store-screenshot-ready"

    let scene: AppStoreScreenshotScene
    let appearance: AppAppearance
    let settleDelay: TimeInterval

    static var current: AppStoreScreenshotConfiguration? {
        parse(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    static func parse(
        arguments: [String],
        environment: [String: String] = [:]
    ) -> AppStoreScreenshotConfiguration? {
        guard arguments.contains("--app-store-screenshots")
            || environment["CODEXBAR_APP_STORE_SCREENSHOTS"] == "1"
        else {
            return nil
        }

        let scene = value(after: "--app-store-scene", in: arguments)
            .flatMap(AppStoreScreenshotScene.init(rawValue:))
            ?? .dashboardOverview
        let appearance = value(after: "--app-store-appearance", in: arguments)
            .flatMap(AppAppearance.init(rawValue:))
            ?? .light
        let settleDelay = value(after: "--app-store-settle-seconds", in: arguments)
            .flatMap(TimeInterval.init)
            ?? environment["CODEXBAR_APP_STORE_SETTLE_SECONDS"].flatMap(TimeInterval.init)
            ?? 2

        return AppStoreScreenshotConfiguration(
            scene: scene,
            appearance: appearance,
            settleDelay: min(max(settleDelay, 0), 30)
        )
    }

    private static func value(after argument: String, in arguments: [String]) -> String? {
        guard
            let index = arguments.firstIndex(of: argument),
            arguments.indices.contains(index + 1)
        else {
            return nil
        }

        return arguments[index + 1]
    }
}

@MainActor
enum AppStoreScreenshotFixtures {
    private static let captureDate = Date()
    static let applicationDefaults = isolatedDefaults()
    static let widgetDefaults = isolatedDefaults()
    private static let widgetAccessGuard: WidgetAccessGuard = {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("screenshot-widget-access-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return WidgetAccessGuard(directory: directory)
    }()

    private static func isolatedDefaults() -> UserDefaults {
        let suite = "com.hemsoft.CodexBarIOS.screenshot.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            preconditionFailure("Cannot create isolated screenshot storage")
        }
        return defaults
    }

    static func featureAccount(for scene: AppStoreScreenshotScene, in store: ProviderConfigurationStore) {
        switch scene {
        case .grok: store.updateDashboardCardOrder([AppStoreScreenshotFixtureID.grokAccount])
        case .githubBilling: store.updateDashboardCardOrder([AppStoreScreenshotFixtureID.githubBillingAccount])
        default: break
        }
    }

    static func results(for configurationStore: ProviderConfigurationStore) -> [ProviderUsageResult] {
        let samples = Dictionary(uniqueKeysWithValues: DemoUsageProvider.samples.map { ($0.providerID, $0) })
        let capturedAt = captureDate

        return configurationStore.visibleConfigurations.compactMap { configuration in
            guard let sample = samples[configuration.providerID] else {
                return nil
            }

            return ProviderUsageResult(
                accountID: configuration.id,
                providerID: sample.providerID,
                title: sample.providerID == .openCodeZen
                    ? configuration.openCodeDisplayName(
                        hasGoUsage: !sample.bars.isEmpty,
                        hasZenBalance: sample.creditsRemaining != nil
                    )
                    : configuration.displayName,
                plan: showcasePlan(for: sample),
                subtitle: showcaseSubtitle(for: sample),
                bars: captureBars(showcaseBars(sample.bars, providerID: sample.providerID), providerID: sample.providerID),
                creditsRemaining: sample.creditsRemaining,
                monetaryMetrics: sample.monetaryMetrics,
                usageMessages: sample.usageMessages,
                dashboardUsageMessages: sample.dashboardUsageMessages,
                cardInformationSections: sample.cardInformationSections,
                fetchedAt: capturedAt
            )
        }
    }

    private static func showcasePlan(for sample: DemoUsageProvider) -> ProviderPlanDescriptor? {
        switch sample.providerID {
        case .grok:
            return ProviderPlanDescriptor(identifier: "grok.pro", displayLabel: "SUPERGROK", accessibilityLabel: "SuperGrok")
        case .cursor:
            return ProviderPlanDescriptor(identifier: "cursor.pro", displayLabel: "PRO", accessibilityLabel: "Pro")
        default:
            return sample.plan
        }
    }

    private static func showcaseSubtitle(for sample: DemoUsageProvider) -> String {
        switch sample.providerID {
        case .codex:
            return "Personal account"
        case .grok:
            return "Weekly pool and extra credits"
        case .xSubscription:
            return "Shared weekly pool"
        case .claude:
            return "Connected account"
        default:
            return sample.subtitle
        }
    }

    private static func showcaseBars(_ bars: [UsageBar], providerID: ProviderID) -> [UsageBar] {
        guard providerID == .copilot else { return bars }
        return bars.map { bar in
            guard bar.stableKey == "premium-interactions" else { return bar }
            return UsageBar(
                id: bar.id, stableKey: bar.stableKey, label: bar.label,
                used: 84, limit: bar.limit,
                resetDescription: bar.resetDescription, resetsAt: bar.resetsAt,
                resetDisplayStyle: bar.resetDisplayStyle,
                fractionlessUsageText: bar.fractionlessUsageText,
                projectionCurrent: bar.projectionCurrent,
                projectionLimit: bar.projectionLimit,
                projectionPeriodStart: bar.projectionPeriodStart,
                projectionPeriodEnd: bar.projectionPeriodEnd,
                showProjectionOnCurrentBar: bar.showProjectionOnCurrentBar,
                projectionDescriptionOverride: bar.projectionDescriptionOverride,
                projectionSignificanceOverride: bar.projectionSignificanceOverride,
                usesMinimumPositivePercent: bar.usesMinimumPositivePercent
            )
        }
    }

    private static func captureBars(_ bars: [UsageBar], providerID: ProviderID) -> [UsageBar] {
        let monthlyProvider = [ProviderID.cursor, .githubBilling].contains(providerID)
        return bars.map { bar in
            let isMonthly = monthlyProvider || bar.label.localizedCaseInsensitiveContains("monthly")
            guard isMonthly else { return bar }
            return UsageBar(
                id: bar.id, stableKey: bar.stableKey, label: bar.label,
                used: bar.used, limit: bar.limit,
                resetDescription: "Resets next month", resetsAt: nil, resetDisplayStyle: .verbatim,
                fractionlessUsageText: bar.fractionlessUsageText,
                projectionCurrent: bar.projectionCurrent,
                projectionLimit: bar.projectionLimit,
                projectionPeriodStart: bar.projectionPeriodStart,
                projectionPeriodEnd: bar.projectionPeriodEnd,
                showProjectionOnCurrentBar: bar.showProjectionOnCurrentBar,
                projectionDescriptionOverride: bar.projectionDescriptionOverride,
                projectionSignificanceOverride: bar.projectionSignificanceOverride,
                usesMinimumPositivePercent: bar.usesMinimumPositivePercent
            )
        }
    }

    static func historyStore(
        for results: [ProviderUsageResult],
        extendedRange: Bool = false
    ) -> UsageHistoryStore {
        let store = UsageHistoryStore(defaults: isolatedDefaults())
        let dayCount = extendedRange ? 90 : 8
        let latestDate = captureDate

        for dayOffset in 0..<dayCount {
            let capturedAt = latestDate.addingTimeInterval(TimeInterval(dayOffset - dayCount + 1) * 86_400)
            let isFinalSample = dayOffset == dayCount - 1
            let dailyResults = results.map { result in
                historicalResult(for: result, dayOffset: dayOffset, dayCount: dayCount, isFinal: isFinalSample, at: capturedAt)
            }
            store.record(results: dailyResults, now: latestDate)
        }

        return store
    }

    private static func historicalResult(
        for result: ProviderUsageResult,
        dayOffset: Int,
        dayCount: Int,
        isFinal: Bool,
        at capturedAt: Date
    ) -> ProviderUsageResult {
        if isFinal {
            return ProviderUsageResult(
                accountID: result.accountID,
                providerID: result.providerID,
                title: result.title,
                plan: result.plan,
                subtitle: result.subtitle,
                bars: result.bars,
                creditsRemaining: result.creditsRemaining,
                monetaryMetrics: result.monetaryMetrics,
                fetchedAt: capturedAt
            )
        }
        let daysBeforeEnd = dayCount - 1 - dayOffset
        let scaledBars = result.bars.enumerated().map { barIndex, bar in
            let finalFraction = bar.limit > 0 ? min(max(bar.used / bar.limit, 0.08), 0.95) : 0
            let barFraction = bar.limit > 0
                ? historyBarFraction(
                    daysBeforeEnd: daysBeforeEnd,
                    finalFraction: finalFraction,
                    barIndex: barIndex,
                    providerID: result.providerID
                )
                : 0
            return UsageBar(
                stableKey: bar.stableKey,
                label: bar.label,
                used: bar.limit * barFraction,
                limit: bar.limit,
                resetDescription: bar.resetDescription,
                projectionDescriptionOverride: bar.projectionDescriptionOverride,
                projectionSignificanceOverride: bar.projectionSignificanceOverride
            )
        }
        let scaledCredits = result.creditsRemaining.map { finalBalance in
            let cycleBump = Double(((dayOffset + 3) / 14) % 2) * 3.5
            return max(finalBalance + Double(daysBeforeEnd) * 0.45 - cycleBump, 1.5)
        }
        return ProviderUsageResult(
            accountID: result.accountID,
            providerID: result.providerID,
            title: result.title,
            plan: result.plan,
            subtitle: result.subtitle,
            bars: scaledBars,
            creditsRemaining: scaledCredits,
            monetaryMetrics: result.monetaryMetrics,
            fetchedAt: capturedAt
        )
    }

    private static func historyBarFraction(
        daysBeforeEnd: Int,
        finalFraction: Double,
        barIndex: Int,
        providerID: ProviderID
    ) -> Double {
        if daysBeforeEnd <= 5 {
            let currentWeekDrop = [0.0, 0.08, 0.17, 0.27, 0.38, 0.49][daysBeforeEnd]
            return min(max(finalFraction - currentWeekDrop, 0.08), 0.92)
        }
        let phaseShift: Int = switch providerID {
        case .codex: 0
        case .claude: 1
        case .copilot: 2
        case .cursor: 3
        case .githubBilling: 4
        case .grok: 1
        case .xSubscription: 2
        case .openCodeZen: 3
        default: 0
        }
        let priorOffset = daysBeforeEnd - 6
        let weekIndex = priorOffset / 7
        // Counts backward from peak day before reset (0.80) down to reset trough (0.14).
        let reverseWeekCurve = [0.80, 0.70, 0.59, 0.48, 0.36, 0.24, 0.14]
        let curveIndex = (priorOffset + phaseShift) % 7
        let weekVariation = [0.04, -0.05, 0.07, -0.02, 0.01][weekIndex % 5]
        let barOffset = Double(barIndex) * 0.04
        return min(max(reverseWeekCurve[curveIndex] + weekVariation + barOffset, 0.10), 0.89)
    }

    static func applyVisualShowcase(
        for scene: AppStoreScreenshotScene,
        results: [ProviderUsageResult],
        in store: ProviderConfigurationStore
    ) {
        if scene == .dashboardDark {
            store.updateDashboardCardOrder([
                AppStoreScreenshotFixtureID.openRouterAccount,
                AppStoreScreenshotFixtureID.openCodeZenAccount,
                AppStoreScreenshotFixtureID.moonshotAccount,
                AppStoreScreenshotFixtureID.grokAccount,
            ])
        }
        if scene == .alerts {
            store.updateUsageAlertsEnabled(true)
            store.updateUsageAlertWarningThreshold(0.75)
            store.updateUsageAlertCriticalThreshold(0.90)
            store.updateUsageAlertBalanceThreshold(15)
        }
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.accountID, $0) })
        applyStyle(.circularRing, accountID: AppStoreScreenshotFixtureID.codexAccount, index: 0, byID: byID, in: store)
        applyStyle(.semicircularDial, accountID: AppStoreScreenshotFixtureID.claudeAccount, index: 0, byID: byID, in: store)
        applyStyle(.segmentedBar, accountID: AppStoreScreenshotFixtureID.copilotAccount, index: 0, byID: byID, in: store)
        applyStyle(.largeNumeric, accountID: AppStoreScreenshotFixtureID.openRouterAccount, index: 0, byID: byID, in: store)
        applyStyle(.largeNumeric, accountID: AppStoreScreenshotFixtureID.moonshotAccount, index: 0, byID: byID, in: store)
    }

    private static func applyStyle(
        _ style: MetricVisualizationStyle,
        accountID: String,
        index: Int,
        byID: [String: ProviderUsageResult],
        in store: ProviderConfigurationStore
    ) {
        guard let metrics = byID[accountID]?.availableMetrics, metrics.indices.contains(index) else { return }
        store.updateVisualizationStyle(style, accountID: accountID, metricID: metrics[index].id)
    }

    static func staticProviders(for results: [ProviderUsageResult]) -> [any UsageProvider] {
        var seen: Set<ProviderID> = []
        return results.compactMap { result in
            guard seen.insert(result.providerID).inserted else { return nil }
            return ScreenshotStaticUsageProvider(result: result)
        }
    }

    static func seedWidgetPreview(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore
    ) {
        let defaults = widgetDefaults
        WidgetSnapshotPublisher.publish(
            results: results,
            configurationStore: configurationStore,
            access: SnapshotProAccess(isProLocked: false, proAccessEndsAt: nil),
            snapshotDefaults: defaults,
            accessGuard: widgetAccessGuard
        )
        WidgetSnapshotStore.saveBuilderConfiguration(
            CodexBarWidgetBuilderConfiguration(
                layout: .fourTiles,
                selectedTileIDs: [
                    "provider.\(AppStoreScreenshotFixtureID.codexAccount)",
                    "provider.\(AppStoreScreenshotFixtureID.copilotAccount)",
                    "provider.\(AppStoreScreenshotFixtureID.openRouterAccount)",
                    "provider.\(AppStoreScreenshotFixtureID.openCodeZenAccount)",
                ],
                displayModes: [.fullBar, .compactPercent, .balanceOnly, .balanceOnly]
            ),
            defaults: defaults
        )
    }

    static func markReady(
        scene: AppStoreScreenshotScene,
        entitlement: ProEntitlement,
        configurationStore: ProviderConfigurationStore,
        historyStore: UsageHistoryStore
    ) {
        precondition(entitlement.isResolved && entitlement.hasAccess == scene.hasProAccess)
        precondition(configurationStore.accountAccess.isResolved)
        precondition(historyStore.accessPolicy.hasProAccess == scene.hasProAccess)
        guard let cachesDirectory = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first else {
            return
        }

        let readyFile = cachesDirectory.appendingPathComponent(
            AppStoreScreenshotConfiguration.readyFileName
        )
        let receipt: [String: Any] = [
            "scene": scene.rawValue,
            "hasProAccess": entitlement.hasAccess,
            "isResolved": entitlement.isResolved,
            "visibleAccountCount": configurationStore.visibleConfigurations.count,
            "historyDayLimit": historyStore.accessPolicy.hasProAccess ? 90 : 7,
            "providerData": "synthetic",
            "purchaseEvidence": "in-memory fixture, not StoreKit",
            "storage": "UUID-isolated defaults and in-memory credentials",
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: readyFile.appendingPathExtension("json"), options: .atomic)
            try Data(scene.rawValue.utf8).write(to: readyFile, options: .atomic)
        } catch {
            assertionFailure("Cannot publish screenshot readiness: \(error)")
        }
    }
}

private struct ScreenshotStaticUsageProvider: UsageProvider {
    let result: ProviderUsageResult
    var providerID: ProviderID { result.providerID }

    func fetchUsage(for configuration: ProviderAccountConfiguration) async throws -> ProviderUsageResult {
        result
    }
}
#endif
