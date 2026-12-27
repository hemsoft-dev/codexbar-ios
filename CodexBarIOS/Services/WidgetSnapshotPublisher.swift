import Foundation
import WidgetKit
#if os(iOS)
import UIKit
#endif

private struct PreparedWidgetPublishPayload: Sendable {
    let providerSnapshots: [CodexBarWidgetProviderSnapshot]
    let access: SnapshotProAccess
    let refreshInterval: WidgetRefreshInterval
    let now: Date
    let accessSample: ProEntitlementClockSample?
}

private final class WidgetSnapshotPublishWorker: @unchecked Sendable {
    static let shared = WidgetSnapshotPublishWorker()
    private let queue = DispatchQueue(
        label: "com.hemsoft.CodexBarIOS.widgetSnapshotPublish",
        qos: .utility
    )

    func enqueue(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }
}

/// Coordinates background-task assertions protecting App Group file locking.
/// Queued work checks `tryBeginProtectedSection()` before acquiring `flock`, so
/// work that has not started aborts cleanly on expiration without blocking the
/// main thread. If expiration arrives while a worker is already mid-lock, the
/// expiration handler waits up to `timeout` for the lock section to finish
/// before ending the assertion.
final class WidgetBackgroundTaskHold: @unchecked Sendable {
    private let condition = NSCondition()
    private var protectedSections = 0
    private var expirationRequested = false
    private var ended = false

    var isEnded: Bool {
        condition.lock()
        defer { condition.unlock() }
        return ended
    }

    var isExpirationRequested: Bool {
        condition.lock()
        defer { condition.unlock() }
        return expirationRequested
    }

    var hasProtectedSection: Bool {
        condition.lock()
        defer { condition.unlock() }
        return protectedSections > 0
    }

    /// Enters a lock-protected section unless expiration has already been requested
    /// or the assertion has ended.
    func tryBeginProtectedSection() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !expirationRequested, !ended else { return false }
        protectedSections += 1
        return true
    }

    func endProtectedSection() {
        condition.lock()
        if protectedSections > 0 { protectedSections -= 1 }
        if protectedSections == 0 { condition.broadcast() }
        condition.unlock()
    }

    /// Marks expiration requested and waits up to `timeout` seconds for any active
    /// locked section to finish. Returns immediately if no section is active.
    /// Returns true if all protected sections drained before the timeout.
    @discardableResult
    func requestExpirationAndWait(timeout: TimeInterval = 2.0) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        expirationRequested = true
        guard protectedSections > 0 else { return true }
        let deadline = Date().addingTimeInterval(max(timeout, 0))
        while protectedSections > 0 {
            if !condition.wait(until: deadline) {
                break
            }
        }
        return protectedSections == 0
    }

    /// Marks the assertion ended. Returns false if it was already ended.
    func markEnded() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        if ended { return false }
        ended = true
        return true
    }
}

#if os(iOS)
private final class WidgetBackgroundTaskToken: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    let hold = WidgetBackgroundTaskHold()

    @MainActor
    static func begin(name: String) -> WidgetBackgroundTaskToken {
        let token = WidgetBackgroundTaskToken()
        let identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            // Expiration runs on the main thread. Queued work that has not yet
            // entered the lock section will see expirationRequested and skip
            // acquiring flock; active lock I/O finishes within the bounded wait.
            _ = token.hold.requestExpirationAndWait(timeout: 2.0)
            token.end()
        }
        token.store(identifier)
        return token
    }

    var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return taskID != .invalid
    }

    private func store(_ identifier: UIBackgroundTaskIdentifier) {
        lock.lock()
        taskID = identifier
        lock.unlock()
    }

    func end() {
        let identifierToEnd: UIBackgroundTaskIdentifier = {
            lock.lock()
            defer { lock.unlock() }
            let current = taskID
            taskID = .invalid
            return current
        }()
        _ = hold.markEnded()
        guard identifierToEnd != .invalid else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UIApplication.shared.endBackgroundTask(identifierToEnd)
            }
        } else {
            Task { @MainActor in
                UIApplication.shared.endBackgroundTask(identifierToEnd)
            }
        }
    }
}
#endif

@MainActor
enum WidgetSnapshotPublisher {
    private static var appLiveAccessGuard: WidgetAccessGuard {
        let directory = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: CodexBarWidgetConstants.appGroupIdentifier
        )
        #if os(iOS)
        let protector = WidgetAccessBackgroundTaskProtector {
            // Defer rather than acquiring an unprotected App Group lock off the main thread.
            guard Thread.isMainThread else { return nil }
            let token = MainActor.assumeIsolated {
                WidgetBackgroundTaskToken.begin(name: "com.hemsoft.CodexBarIOS.widgetAccessLock")
            }
            guard token.isValid, token.hold.tryBeginProtectedSection() else {
                token.end()
                return nil
            }
            return {
                token.hold.endProtectedSection()
                token.end()
            }
        }
        return WidgetAccessGuard(directory: directory, backgroundTaskProtector: protector)
        #else
        return WidgetAccessGuard(directory: directory)
        #endif
    }

    static func publish(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore,
        access: SnapshotProAccess = .locked,
        now: Date = Date(),
        dateTimeFormatter: UserFacingDateTimeFormatter = .current
    ) {
        publish(
            results: results, configurationStore: configurationStore, access: access,
            snapshotDefaults: WidgetSnapshotStore.userDefaults(), accessGuard: appLiveAccessGuard,
            now: now, dateTimeFormatter: dateTimeFormatter
        )
    }

    // Injecting snapshot storage also requires an explicit guard. Fixture suites
    // can never silently write the live App Group observation file.
    static func publish(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore,
        access: SnapshotProAccess = .locked,
        snapshotDefaults: UserDefaults?,
        accessGuard: WidgetAccessGuard,
        now: Date = Date(),
        dateTimeFormatter: UserFacingDateTimeFormatter = .current,
        accessSample: ProEntitlementClockSample? = nil
    ) {
        let payload = preparePayload(
            results: results,
            configurationStore: configurationStore,
            access: access,
            now: now,
            dateTimeFormatter: dateTimeFormatter,
            accessSample: accessSample
        )
        let outcome = performPublish(
            payload: payload,
            snapshotDefaults: snapshotDefaults,
            accessGuard: accessGuard,
            skipSnapshotOnDeferral: false
        )
        if outcome != .deferred {
            WidgetCenter.shared.reloadTimelines(ofKind: CodexBarWidgetConstants.widgetKind)
        }
    }

    /// Moves widget snapshot persistence and App Group file locking off the main
    /// thread while holding an iOS background task assertion so the process is
    /// not suspended mid-lock (0xdead10cc).
    static func publishInBackground(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore,
        access: SnapshotProAccess = .locked,
        snapshotSuiteName: String = CodexBarWidgetConstants.appGroupIdentifier,
        accessGuard: WidgetAccessGuard = .live,
        now: Date = Date(),
        dateTimeFormatter: UserFacingDateTimeFormatter = .current,
        accessSample: ProEntitlementClockSample? = nil,
        onComplete: (@MainActor @Sendable (WidgetAccessPublishOutcome) -> Void)? = nil
    ) {
        let payload = preparePayload(
            results: results,
            configurationStore: configurationStore,
            access: access,
            now: now,
            dateTimeFormatter: dateTimeFormatter,
            accessSample: accessSample
        )
        #if os(iOS)
        let backgroundTask = WidgetBackgroundTaskToken.begin(
            name: "com.hemsoft.CodexBarIOS.widgetSnapshotPublish"
        )
        guard backgroundTask.isValid else {
            onComplete?(.deferred)
            return
        }
        #endif

        WidgetSnapshotPublishWorker.shared.enqueue {
            #if os(iOS)
            defer { backgroundTask.end() }
            guard backgroundTask.hold.tryBeginProtectedSection() else {
                if let onComplete {
                    Task { @MainActor in onComplete(.deferred) }
                }
                return
            }
            #endif
            let outcome: WidgetAccessPublishOutcome = {
                #if os(iOS)
                defer { backgroundTask.hold.endProtectedSection() }
                #endif
                let defaults = WidgetSnapshotStore.userDefaults(suiteName: snapshotSuiteName)
                return Self.performPublish(
                    payload: payload,
                    snapshotDefaults: defaults,
                    accessGuard: accessGuard,
                    skipSnapshotOnDeferral: true
                )
            }()
            if outcome != .deferred {
                WidgetCenter.shared.reloadTimelines(ofKind: CodexBarWidgetConstants.widgetKind)
            }
            if let onComplete {
                Task { @MainActor in
                    onComplete(outcome)
                }
            }
        }
    }

    static func publishSettings(configurationStore: ProviderConfigurationStore) {
        WidgetSnapshotStore.saveRefreshInterval(configurationStore.widgetRefreshInterval)
        WidgetCenter.shared.reloadTimelines(ofKind: CodexBarWidgetConstants.widgetKind)
    }

    static func publishSettingsInBackground(
        configurationStore: ProviderConfigurationStore,
        snapshotSuiteName: String = CodexBarWidgetConstants.appGroupIdentifier,
        onComplete: (@MainActor @Sendable (WidgetAccessPublishOutcome) -> Void)? = nil
    ) {
        let interval = configurationStore.widgetRefreshInterval
        #if os(iOS)
        let backgroundTask = WidgetBackgroundTaskToken.begin(
            name: "com.hemsoft.CodexBarIOS.widgetSettingsPublish"
        )
        guard backgroundTask.isValid else {
            onComplete?(.deferred)
            return
        }
        #endif

        WidgetSnapshotPublishWorker.shared.enqueue {
            #if os(iOS)
            defer { backgroundTask.end() }
            guard backgroundTask.hold.tryBeginProtectedSection() else {
                if let onComplete {
                    Task { @MainActor in onComplete(.deferred) }
                }
                return
            }
            #endif
            do {
                #if os(iOS)
                defer { backgroundTask.hold.endProtectedSection() }
                #endif
                let defaults = WidgetSnapshotStore.userDefaults(suiteName: snapshotSuiteName)
                WidgetSnapshotStore.saveRefreshInterval(interval, defaults: defaults)
            }
            WidgetCenter.shared.reloadTimelines(ofKind: CodexBarWidgetConstants.widgetKind)
            if let onComplete {
                Task { @MainActor in
                    onComplete(.installed)
                }
            }
        }
    }

    private static func preparePayload(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore,
        access: SnapshotProAccess,
        now: Date,
        dateTimeFormatter: UserFacingDateTimeFormatter,
        accessSample: ProEntitlementClockSample?
    ) -> PreparedWidgetPublishPayload {
        let displayable = access.isProLocked ? [] : orderedDisplayableResults(
            results: results,
            configurationStore: configurationStore,
            now: now
        )
        let severityThresholds = configurationStore.usageAlertSettings.severityThresholds
        let providerSnapshots = displayable.map { result in
            let configuration = configurationStore.configuration(accountID: result.accountID)
            let barsAreFresh = result.hasFreshBars
            let plan = result.providerID.supportsPlanBadge ? result.plan : nil
            return CodexBarWidgetProviderSnapshot(
                accountID: result.accountID,
                providerID: result.providerID.rawValue,
                title: result.providerID.usesXAIConsumerAuth ? (configuration?.displayName ?? result.title) : result.title,
                subtitle: statusText(for: result, configurationStore: configurationStore),
                planIdentifier: plan?.identifier,
                planDisplayLabel: plan?.displayLabel,
                planAccessibilityLabel: plan?.accessibilityLabel,
                groupID: configuration?.groupID,
                groupName: configurationStore.group(for: configuration?.groupID)?.name,
                bars: result.enabledBarIndices.map { index in
                    let bar = result.bars[index]
                    let metricID = bar.metricIdentifier(
                        providerID: result.providerID,
                        index: index
                    )
                    let projectedFraction = barsAreFresh ? bar.projectedFraction(at: now) : nil
                    let projectedSeverity = barsAreFresh
                        ? bar.projectedSeverity(at: now, thresholds: severityThresholds)
                        : nil
                    let projectionParts = barsAreFresh ? bar.projectionDescriptionParts(at: now) : nil
                    return CodexBarWidgetUsageBarSnapshot(
                        id: stableBarID(
                            accountID: result.accountID,
                            providerID: result.providerID,
                            bar: bar,
                            index: index,
                            metricID: metricID
                        ),
                        metricID: metricID,
                        label: bar.label,
                        fractionUsed: bar.fractionUsed,
                        usageText: bar.usageText,
                        resetDescription: bar.localizedResetDescription(
                            at: now,
                            dateTimeFormatter: dateTimeFormatter
                        ),
                        resetsAt: bar.resetsAt,
                        resetDisplayStyle: bar.resetDisplayStyle,
                        severity: barsAreFresh
                            ? CodexBarWidgetSeverity(
                                bar.severity(using: severityThresholds)
                            )
                            : .normal,
                        projectedFraction: projectedFraction,
                        projectionDescription: projectionParts?.formatted(using: dateTimeFormatter),
                        projectionLeadingText: projectionParts?.leadingText,
                        projectionTimestamp: projectionParts?.timestamp,
                        projectionTrailingText: projectionParts?.trailingText,
                        projectedSeverity: projectedSeverity.map(CodexBarWidgetSeverity.init),
                        visualizationStyle: configurationStore.visualizationStyle(
                            accountID: result.accountID,
                            metricID: bar.metricIdentifier(
                                providerID: result.providerID,
                                index: index
                            )
                        ),
                        allowsGauge: !bar.isUnboundedNumeric
                    )
                },
                creditsRemaining: result.freshCreditsRemaining,
                monetaryMetrics: result.monetaryMetrics.map { metric in
                    CodexBarWidgetMonetaryMetricSnapshot(
                        kind: metric.kind.rawValue,
                        label: metric.label,
                        minorUnits: metric.minorUnits,
                        currencyCode: metric.currencyCode,
                        decimalPlaces: metric.decimalPlaces,
                        detail: metric.detail
                    )
                },
                usageMessages: result.usageMessages,
                barsFetchedAt: result.barsFetchedAt,
                creditsFetchedAt: result.creditsFetchedAt,
                monetaryMetricsFetchedAt: result.monetaryMetrics.isEmpty ? nil : result.fetchedAt,
                fetchedAt: result.fetchedAt,
                severity: CodexBarWidgetSeverity(
                    result.highestSeverity(
                        at: now,
                        thresholds: severityThresholds
                    )
                )
            )
        }

        return PreparedWidgetPublishPayload(
            providerSnapshots: providerSnapshots,
            access: access,
            refreshInterval: configurationStore.widgetRefreshInterval,
            now: now,
            accessSample: accessSample
        )
    }

    private nonisolated static func performPublish(
        payload: PreparedWidgetPublishPayload,
        snapshotDefaults: UserDefaults?,
        accessGuard: WidgetAccessGuard,
        skipSnapshotOnDeferral: Bool
    ) -> WidgetAccessPublishOutcome {
        let access = payload.access
        let accessSample = payload.accessSample ?? ProEntitlementSystemClock.sample(at: payload.now)
        let previousSnapshot = WidgetSnapshotStore.loadSnapshot(defaults: snapshotDefaults)
        let previousPublication = previousSnapshot.accessPublication
        let grant = access.proAccessEndsAt.flatMap { deadline in
            access.clockAnchor.map { WidgetFiniteGrant(deadline: deadline, signedAt: $0.latestSignedAt, environment: access.environment) }
        }
        var acceptedVerifications = previousPublication?.acceptedVerifications ?? [:]
        var observedPartitions = previousPublication?.observedPartitions ?? []
        if let generation = access.verificationGeneration { acceptedVerifications[access.environment.rawValue] = generation }
        if access.proAccessEndsAt != nil { observedPartitions.insert(access.environment.rawValue) }
        let sameAccess = previousSnapshot.isProLocked == access.isProLocked
            && previousSnapshot.proAccessEndsAt == access.proAccessEndsAt
            && previousPublication?.finiteGrant == grant && previousPublication?.environment == access.environment
        let proposedPublication = WidgetAccessPublication(
            id: sameAccess ? (previousPublication?.id ?? UUID()) : UUID(), finiteGrant: grant,
            verificationGeneration: access.verificationGeneration ?? acceptedVerifications[access.environment.rawValue],
            acceptedVerifications: acceptedVerifications, observedPartitions: observedPartitions, environment: access.environment
        )
        let outcome = accessGuard.publishWithOutcome(
            proposedPublication, locked: access.isProLocked, anchor: access.clockAnchor,
            replacing: previousPublication, sample: accessSample
        )
        if outcome == .deferred, skipSnapshotOnDeferral {
            return .deferred
        }
        var failedObservedPartitions = previousPublication?.observedPartitions ?? []
        if let deadline = access.proAccessEndsAt,
           access.clockAnchor?.effectiveDate(at: accessSample).map({ $0 < deadline }) != true {
            failedObservedPartitions.insert(access.environment.rawValue)
        }
        // Failed initial installation remains retryable, but previously observed
        // partitions and consumed verification generations survive every failure.
        let publication = outcome == .installed ? proposedPublication : WidgetAccessPublication(
            id: proposedPublication.id, finiteGrant: grant,
            verificationGeneration: previousPublication?.acceptedVerifications[access.environment.rawValue],
            acceptedVerifications: previousPublication?.acceptedVerifications ?? [:],
            observedPartitions: failedObservedPartitions, environment: access.environment
        )
        let snapshot = CodexBarWidgetSnapshot(
            generatedAt: payload.now,
            results: payload.providerSnapshots,
            isProLocked: access.isProLocked,
            proAccessEndsAt: access.proAccessEndsAt,
            accessPublication: publication
        )

        WidgetSnapshotStore.saveSnapshot(snapshot, defaults: snapshotDefaults)
        WidgetSnapshotStore.saveRefreshInterval(payload.refreshInterval, defaults: snapshotDefaults)
        return outcome
    }

    private static func orderedDisplayableResults(
        results: [ProviderUsageResult],
        configurationStore: ProviderConfigurationStore,
        now: Date
    ) -> [ProviderUsageResult] {
        let resultsByAccountID = Dictionary(
            uniqueKeysWithValues: results.map { ($0.accountID, $0) }
        )
        let displayable: [ProviderUsageResult] = configurationStore.configurations.compactMap { configuration in
            guard configurationStore.shouldDisplayOnDashboard(configuration),
                  !configurationStore.accountAccess.isPaused(accountID: configuration.id) else {
                return nil
            }
            return resultsByAccountID[configuration.id]
        }

        return DashboardUsageSorter.orderedResults(
            displayable,
            mode: configurationStore.dashboardOrderingMode,
            manualOrder: configurationStore.dashboardCardOrder,
            now: now,
            severityThresholds: configurationStore.usageAlertSettings.severityThresholds
        )
    }

    private static func statusText(
        for result: ProviderUsageResult,
        configurationStore: ProviderConfigurationStore
    ) -> String {
        guard let configuration = configurationStore.configuration(accountID: result.accountID) else {
            return result.subtitle
        }

        if configurationStore.isConfigured(configuration) {
            if result.subtitle.localizedCaseInsensitiveContains("not configured") {
                return configurationStore.statusText(for: configuration)
            }

            return result.subtitle
        }

        return configurationStore.statusText(for: configuration)
    }

    private static func stableBarID(
        accountID: String,
        providerID: ProviderID,
        bar: UsageBar,
        index: Int,
        metricID: String
    ) -> String {
        // Visible Claude window labels must not change saved widget tile IDs.
        if providerID == .claude,
            bar.stableKey == "session"
                || bar.stableKey?.hasPrefix("session-scoped-") == true {
            let legacyLabel: String
            if bar.stableKey == "session" {
                legacyLabel = bar.legacyWidgetKey ?? "5-hour usage limit"
            } else {
                legacyLabel = bar.label.replacingOccurrences(
                    of: "current session",
                    with: "5-hour usage limit",
                    options: .caseInsensitive
                )
            }
            let suffix = normalizedBarLabel(legacyLabel)
            return "\(accountID).\(index).\(suffix)"
        }
        // Keep existing saved Claude weekly tiles resolvable when the visible label becomes more specific.
        if providerID == .claude,
           bar.stableKey == ClaudeUsageIdentity.allModelsWeeklyStableKey {
            return "\(accountID).\(ClaudeUsageIdentity.allModelsWeeklyLegacyKey)"
        }
        if providerID == .claude,
           let legacyKey = ClaudeUsageIdentity.legacyScopedWeeklyKey(for: bar.stableKey) {
            return "\(accountID).\(legacyKey)"
        }
        if providerID == .claude,
           bar.stableKey?.hasPrefix("weekly-scoped-") == true {
            return "\(accountID).\(index).\(normalizedBarLabel(bar.label))"
        }

        return "\(accountID).\(metricID)"
    }

    private static func normalizedBarLabel(_ label: String) -> String {
        label
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }
}

private extension CodexBarWidgetSeverity {
    init(_ severity: UsageSeverity) {
        switch severity {
        case .normal:
            self = .normal
        case .warning:
            self = .warning
        case .critical:
            self = .critical
        }
    }
}
