import SwiftUI
import UIKit
import XCTest
@testable import CodexBarWatch

final class WatchComplicationCompatibilityTests: XCTestCase {
    func testSavedCursorMetricsSurviveSemanticIdentityUpgrade() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let resolver = WatchComplicationResolver()

        let cursorModels = resolver.resolve(
            snapshot: snapshot(
                accountID: "cursor.personal",
                providerName: "Cursor",
                metricID: "cursor.cursor-models",
                fraction: 1.374,
                at: now
            ),
            selection: WatchComplicationSelection(
                accountID: "cursor.personal",
                metricID: "cursor.auto"
            ),
            at: now
        )
        let otherModels = resolver.resolve(
            snapshot: snapshot(
                accountID: "cursor.personal",
                providerName: "Cursor",
                metricID: "cursor.other-models",
                fraction: 1.18,
                at: now
            ),
            selection: WatchComplicationSelection(
                accountID: "cursor.personal",
                metricID: "cursor.api"
            ),
            at: now
        )

        XCTAssertEqual(cursorModels.availability, .value)
        XCTAssertEqual(cursorModels.exactValue, "137%")
        XCTAssertEqual(cursorModels.usedFraction, 1.374)
        XCTAssertEqual(cursorModels.clampedUsedFraction, 1)
        XCTAssertEqual(otherModels.availability, .value)
        XCTAssertEqual(otherModels.exactValue, "118%")
        XCTAssertEqual(otherModels.usedFraction, 1.18)
        XCTAssertEqual(otherModels.clampedUsedFraction, 1)
    }

    func testSavedFableSelectionsKeepTheirAccountAndAllowanceIdentity() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let id = "claude.weekly-scoped-fable"
        let first = WatchAccountSnapshot(id: "claude.first", providerName: "Claude", accountLabel: "First", fetchedAt: now,
                                        metrics: [WatchMetricSnapshot(id: id, label: "Fable weekly usage limit", exactValue: "21%")])
        let second = WatchAccountSnapshot(id: "claude.second", providerName: "Claude", accountLabel: "Second", fetchedAt: now,
                                         metrics: [WatchMetricSnapshot(id: id, label: "Fable weekly usage limit", exactValue: "7%")])
        let snapshot = WatchDashboardSnapshot(generatedAt: now, refreshIntervalSeconds: 300, accounts: [first, second])
        let resolver = WatchComplicationResolver()
        for (account, expected) in [(first.id, "21%"), (second.id, "7%")] {
            for alias in ["fable5", "fable51", "claudefable", "claudefable5", "claudefable51"] {
                let legacy = "claude.weekly-scoped-\(alias)"
                let selected = resolver.resolve(snapshot: snapshot,
                                                selection: WatchComplicationSelection(accountID: account, metricID: legacy), at: now)
                XCTAssertEqual(selected.exactValue, expected)
                XCTAssertEqual(selected.metricLabel, "Fable weekly usage limit")
                let choice = try XCTUnwrap(WatchComplicationChoiceCatalog(snapshot: snapshot).metrics(for: ["\(account)::\(legacy)"]).first)
                XCTAssertEqual(choice.accountID, account)
                XCTAssertEqual(choice.metricID, id)
            }
        }
        let missing = WatchAccountSnapshot(id: first.id, providerName: "Claude", accountLabel: "First", fetchedAt: now,
                                          metrics: [WatchMetricSnapshot(id: "claude.session", label: "5-hour", exactValue: "42%")])
        let absent = WatchDashboardSnapshot(generatedAt: now, refreshIntervalSeconds: 300, accounts: [missing, second])
        let legacy = WatchComplicationSelection(accountID: first.id, metricID: "claude.weekly-scoped-fable5")
        XCTAssertEqual(resolver.resolve(snapshot: absent, selection: legacy, at: now).availability, .unavailable)
        let future = WatchComplicationSelection(accountID: second.id, metricID: "claude.weekly-scoped-fableexperimental")
        XCTAssertEqual(resolver.resolve(snapshot: snapshot, selection: future, at: now).availability, .unavailable)
    }

    func testWatchGaugeTextNormalizesNegativeFractions() {
        let sample = WatchUsageSample(
            id: "negative",
            providerName: "Provider",
            accountLabel: "Account",
            metricLabel: "Usage",
            exactValue: "-5%",
            usedFraction: -0.05,
            severity: .normal,
            resetText: nil,
            visualizationStyle: .circularRing,
            freshnessText: "Updated just now"
        )

        XCTAssertEqual(sample.percentageText, "0%")
        XCTAssertEqual(sample.clampedUsedFraction, 0)
    }

    func testLinkedAccountAndMetricEntitiesResolveAcrossCanonicalAndLegacyIDs() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let snapshot = WatchDashboardSnapshot(
            generatedAt: now, refreshIntervalSeconds: 300,
            accounts: [WatchAccountSnapshot(
                id: "claude.account", legacyAccountIDs: ["legacy-coding", "second-legacy"], providerName: "Claude",
                accountLabel: "Personal", fetchedAt: now,
                metrics: [
                    WatchMetricSnapshot(id: "claude.weekly", label: "Apps weekly", exactValue: "10%"),
                    WatchMetricSnapshot(id: "claude.five-hour", label: "Models 5h", exactValue: "20%"),
                    WatchMetricSnapshot(id: "claude.extra-weekly", label: "Models weekly", exactValue: "31%"),
                ]
            ),
            ]
        )
        for (accountID, metricAccountID) in [
            ("legacy-coding", "claude.account"),
            ("claude.account", "legacy-coding"),
            ("legacy-coding", "second-legacy"),
        ] {
            let selection = WatchComplicationSelection.resolving(
                accountID: accountID, metricAccountID: metricAccountID,
                metricID: "claude.extra-weekly", snapshot: snapshot
            )
            XCTAssertEqual(selection.metricID, "claude.extra-weekly")
            XCTAssertEqual(WatchComplicationResolver().resolve(snapshot: snapshot, selection: selection, at: now).exactValue, "31%")
        }
        let appsSelection = WatchComplicationSelection.resolving(
            accountID: "legacy-coding", metricAccountID: "claude.account", metricID: "claude.weekly", snapshot: snapshot
        )
        XCTAssertEqual(WatchComplicationResolver().resolve(snapshot: snapshot, selection: appsSelection, at: now).exactValue, "10%")
        XCTAssertNil(WatchComplicationSelection.resolving(
            accountID: "legacy-coding", metricAccountID: "unrelated", metricID: "claude.weekly", snapshot: snapshot
        ).metricID)
        XCTAssertNil(WatchComplicationSelection.resolving(
            accountID: "legacy-coding", metricAccountID: "claude.account", metricID: "claude.weekly"
        ).metricID)
    }

    func testOnlyRetiredProviderSelectionsFallBackToAnotherAccount() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let resolver = WatchComplicationResolver()
        let available = snapshot(metricID: "cursor.total", fraction: 0.5, at: now)
        for retired in ["gemini.saved", "antigravity.saved", "greptile.saved"] {
            let value = resolver.resolve(snapshot: available,
                                         selection: WatchComplicationSelection(accountID: retired, metricID: "removed.metric"), at: now)
            XCTAssertEqual(value.availability, .value)
            XCTAssertEqual(value.exactValue, "50%")
        }
        for missing in ["claude.deleted", "cursor.disabled", "unlinked"] {
            for metric in [nil, "claude.session"] as [String?] {
                let value = resolver.resolve(snapshot: available,
                                             selection: WatchComplicationSelection(accountID: missing, metricID: metric), at: now)
                XCTAssertEqual(value.availability, .unavailable)
            }
        }
        let empty = WatchAccountSnapshot(id: "claude.expired", providerName: "Claude", accountLabel: "Expired",
                                         fetchedAt: now, metrics: [])
        let withEmpty = WatchDashboardSnapshot(generatedAt: now, refreshIntervalSeconds: 300,
                                              accounts: [empty] + available.accounts)
        XCTAssertEqual(resolver.resolve(snapshot: withEmpty,
                                        selection: WatchComplicationSelection(accountID: empty.id, metricID: nil), at: now).availability, .unavailable)
        let linked = WatchAccountSnapshot(id: "claude.current", legacyAccountIDs: ["claude.legacy"], providerName: "Claude",
                                          accountLabel: "Personal", fetchedAt: now,
                                          metrics: [WatchMetricSnapshot(id: "claude.session", label: "Session", exactValue: "25%")])
        let linkedSnapshot = WatchDashboardSnapshot(generatedAt: now, refreshIntervalSeconds: 300, accounts: [linked])
        XCTAssertEqual(resolver.resolve(snapshot: linkedSnapshot,
                                        selection: WatchComplicationSelection(accountID: "claude.legacy", metricID: "unknown"),
                                        at: now).availability, .unavailable)
        XCTAssertEqual(resolver.resolve(snapshot: linkedSnapshot,
                                        selection: WatchComplicationSelection(accountID: "claude.legacy", metricID: "claude.session"),
                                        at: now).exactValue, "25%")
    }

    func testCircularComplicationResolvesDistinctProviderBadgesAcrossProviders() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let resolver = WatchComplicationResolver()
        let codex = resolver.resolve(
            snapshot: snapshot(accountID: "codex.abc123", providerName: "ChatGPT / Codex", metricID: "codex.session", fraction: 0.42, at: now),
            selection: WatchComplicationSelection(accountID: "codex.abc123", metricID: "codex.session"),
            at: now
        )
        let claude = resolver.resolve(
            snapshot: snapshot(accountID: "claude.def456", providerName: "Claude", metricID: "claude.session", fraction: 0.78, at: now),
            selection: WatchComplicationSelection(accountID: "claude.def456", metricID: "claude.session"),
            at: now
        )
        XCTAssertEqual(codex.providerID, "codex")
        XCTAssertEqual(claude.providerID, "claude")
        XCTAssertEqual(codex.providerBadge, .asset("WatchCodexGlyph"))
        XCTAssertEqual(claude.providerBadge, .asset("WatchClaudeGlyph"))
        XCTAssertNotEqual(codex.providerBadge, claude.providerBadge)

        let expectedByID: [(String, String, WatchComplicationProviderBadge)] = [
            ("copilot.1", "GitHub Copilot", .asset("WatchCopilotGlyph")),
            ("githubBilling.1", "GitHub Billing", .symbol("creditcard")),
            ("grok.1", "Grok", .symbol("sparkle.magnifyingglass")),
            ("xSubscription.1", "X Subscription", .symbol("x.square")),
            ("openRouter.1", "OpenRouter", .asset("WatchOpenRouterGlyph")),
            ("openCodeZen.1", "OpenCode Go + Zen", .asset("WatchOpenCodeZenGlyph")),
            ("moonshot.1", "Moonshot (Kimi)", .asset("WatchMoonshotGlyph")),
            ("cursor.1", "Cursor", .asset("WatchCursorGlyph")),
            ("museCode.1", "Muse Code", .symbol("music.note")),
            ("antigravityWeb.1", "Antigravity", .symbol("arrow.up.circle")),
        ]
        for (accountID, providerName, expected) in expectedByID {
            let sample = resolver.resolve(
                snapshot: snapshot(accountID: accountID, providerName: providerName, metricID: "m.1", fraction: 0.5, at: now),
                selection: WatchComplicationSelection(accountID: accountID, metricID: "m.1"),
                at: now
            )
            XCTAssertEqual(sample.providerBadge, expected, "Unexpected badge for \(accountID)")
        }

        // Legacy/display-name fallback when providerID is nil and unknown fallback.
        XCTAssertEqual(WatchComplicationProviderBadge.resolve(providerID: nil, providerName: "Codex"), .asset("WatchCodexGlyph"))
        XCTAssertEqual(WatchComplicationProviderBadge.resolve(providerID: nil, providerName: "Claude"), .asset("WatchClaudeGlyph"))
        XCTAssertEqual(WatchComplicationProviderBadge.resolve(providerID: nil, providerName: "Muse Code"), .symbol("music.note"))
        XCTAssertEqual(WatchComplicationProviderBadge.resolve(providerID: nil, providerName: "Unknown Provider"), .symbol("gauge"))
    }

    @MainActor
    func testUserInfoDeliveryAndBackgroundRefreshUpdateComplicationsWithoutTap() async throws {
        let suiteName = "WatchComplicationBackgroundTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let clockDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: clockDirectory) }

        let complicationStore = WatchComplicationSnapshotStore(
            defaults: defaults,
            accessClock: WatchAccessClockStore(directory: clockDirectory)
        )
        var reloadCount = 0
        var hasPending = true
        let store = WatchDashboardStore(
            defaults: defaults,
            complicationStore: complicationStore,
            reloadComplications: { reloadCount += 1 },
            session: nil,
            initialActivationState: .activated,
            hasPendingSessionContent: { hasPending }
        )

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let incoming = WatchDashboardSnapshot(
            generatedAt: now,
            refreshIntervalSeconds: 300,
            accounts: [
                WatchAccountSnapshot(
                    id: "claude.personal",
                    providerName: "Claude",
                    accountLabel: "Personal",
                    fetchedAt: now,
                    metrics: [
                        WatchMetricSnapshot(
                            id: "claude.session",
                            label: "5-hour",
                            usedFraction: 0.64,
                            remainingFraction: 0.36,
                            exactValue: "64%"
                        ),
                    ]
                ),
            ],
            publicationSequence: 1
        )
        let context = WatchDashboardApplicationContext(try incoming.applicationContext())
        // Simulate WatchConnectivity finishing its nonisolated callback (hasPendingSessionContent == false)
        // before the MainActor handoff task has started executing.
        hasPending = false
        store.enqueueDelegateEvent { sequence in
            .userInfo(sequence: sequence, applicationContext: context)
        }
        await store.handleBackgroundWatchConnectivityRefresh(
            timeout: .seconds(2),
            pollInterval: .milliseconds(10)
        )

        XCTAssertEqual(reloadCount, 1)
        let saved = try XCTUnwrap(complicationStore.load())
        let sample = WatchComplicationResolver().resolve(
            snapshot: saved,
            selection: WatchComplicationSelection(accountID: "claude.personal", metricID: "claude.session"),
            at: now
        )
        XCTAssertEqual(sample.exactValue, "64%")
        XCTAssertEqual(sample.providerBadge, .asset("WatchClaudeGlyph"))

        // A late priority userInfo delivery older than the already-applied snapshot is ignored cleanly
        // without triggering ordering recovery or changing saved complication state.
        let older = WatchDashboardSnapshot(
            generatedAt: now.addingTimeInterval(-60),
            refreshIntervalSeconds: 300,
            accounts: incoming.accounts,
            publicationSequence: 0
        )
        let olderContext = WatchDashboardApplicationContext(try older.applicationContext())
        store.enqueueDelegateEvent { sequence in
            .userInfo(sequence: sequence, applicationContext: olderContext)
        }
        await store.handleBackgroundWatchConnectivityRefresh(
            timeout: .seconds(2),
            pollInterval: .milliseconds(10)
        )
        XCTAssertEqual(reloadCount, 1)
        XCTAssertEqual(store.snapshot?.publicationSequence, 1)
        XCTAssertNil(store.decodingError)
        XCTAssertFalse(store.hasScheduledSnapshotRequest)
    }

    @MainActor
    func testCircularComplicationRendersDistinctProviderVisualsAndStates() throws {
        let plugInsURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widgetBundle = try XCTUnwrap(
            Bundle(url: plugInsURL.appendingPathComponent("CodexBarWatchWidget.appex"))
        )
        XCTAssertNotNil(UIImage(named: "WatchCodexGlyph", in: widgetBundle, with: nil))
        XCTAssertNotNil(UIImage(named: "WatchClaudeGlyph", in: widgetBundle, with: nil))

        let codexSame = WatchComplicationSample(
            availability: .value, providerName: "ChatGPT / Codex", accountLabel: "Primary",
            metricLabel: "5-hour", exactValue: "42%", usedFraction: 0.42, severity: .normal,
            resetText: nil, freshnessText: "Updated now", isStale: false, providerID: "codex"
        )
        let claudeSame = WatchComplicationSample(
            availability: .value, providerName: "Claude", accountLabel: "Primary",
            metricLabel: "5-hour", exactValue: "42%", usedFraction: 0.42, severity: .normal,
            resetText: nil, freshnessText: "Updated now", isStale: false, providerID: "claude"
        )
        let codexStale = WatchComplicationSample(
            availability: .value, providerName: "ChatGPT / Codex", accountLabel: "Primary",
            metricLabel: "5-hour", exactValue: "42%", usedFraction: 0.42, severity: .normal,
            resetText: nil, freshnessText: "Updated 2h ago", isStale: true, providerID: "codex"
        )
        let codexPNG = try renderCircularPNG(codexSame, bundle: widgetBundle)
        let claudePNG = try renderCircularPNG(claudeSame, bundle: widgetBundle)
        let stalePNG = try renderCircularPNG(codexStale, bundle: widgetBundle)
        XCTAssertNotEqual(codexPNG, claudePNG, "Codex and Claude circular complications with the same value must render distinctly")
        XCTAssertNotEqual(codexPNG, stalePNG, "Stale circular complication must render distinctly from fresh")

        let captureDirPath = ProcessInfo.processInfo.environment["CODEXBAR_WATCH_COMPLICATION_CAPTURE_DIR"]
        guard let captureDirPath, !captureDirPath.isEmpty else { return }
        let captureDir = URL(fileURLWithPath: captureDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: captureDir, withIntermediateDirectories: true)

        let claudeWarn = WatchComplicationSample(
            availability: .value, providerName: "Claude", accountLabel: "Primary",
            metricLabel: "5-hour", exactValue: "78%", usedFraction: 0.78, severity: .warning,
            resetText: nil, freshnessText: "Updated now", isStale: false, providerID: "claude"
        )
        let copilot = WatchComplicationSample(
            availability: .value, providerName: "GitHub Copilot", accountLabel: "Work",
            metricLabel: "Monthly", exactValue: "35%", usedFraction: 0.35, severity: .normal,
            resetText: nil, freshnessText: "Updated now", isStale: false, providerID: "copilot"
        )
        let cursorNumeric = WatchComplicationSample(
            availability: .value, providerName: "Cursor", accountLabel: "Team",
            metricLabel: "Spend", exactValue: "$12", usedFraction: nil, severity: .normal,
            resetText: nil, freshnessText: "Updated now", isStale: false, providerID: "cursor"
        )
        let comparisonView = VStack(spacing: 14) {
            Text("Circular Complications (watchOS Simulator)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
            renderRow(title: "Full Color", samples: [codexSame, claudeWarn, copilot, cursorNumeric], bundle: widgetBundle, tintColor: nil, dimmed: false)
            renderRow(title: "Tinted", samples: [codexSame, claudeWarn, copilot, cursorNumeric], bundle: widgetBundle, tintColor: .cyan, dimmed: false)
            renderRow(title: "Always-On", samples: [codexSame, claudeWarn, copilot, cursorNumeric], bundle: widgetBundle, tintColor: nil, dimmed: true)
        }
        .padding(16)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        try renderViewPNG(comparisonView).write(to: captureDir.appendingPathComponent("watch-circular-providers-modes.png"))

        let statesView = VStack(spacing: 14) {
            Text("Circular Complication States (watchOS Simulator)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
            renderRow(title: "Fresh / Stale", samples: [codexSame, claudeWarn, codexStale, cursorNumeric], bundle: widgetBundle, tintColor: nil, dimmed: false)
            renderRow(title: "System States", samples: [.locked, .empty, .unavailable], bundle: widgetBundle, tintColor: nil, dimmed: false)
        }
        .padding(16)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        try renderViewPNG(statesView).write(to: captureDir.appendingPathComponent("watch-circular-states.png"))
    }

    @MainActor
    private func renderRow(
        title: String,
        samples: [WatchComplicationSample],
        bundle: Bundle,
        tintColor: Color?,
        dimmed: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.12))
                        WatchCircularComplication(sample: sample, assetBundle: bundle)
                            .padding(3)
                            .environment(\.isLuminanceReduced, dimmed)
                            .environment(\.widgetRenderingMode, tintColor == nil ? .fullColor : .accented)
                    }
                    .frame(width: 50, height: 50)
                    .tint(tintColor)
                    .foregroundStyle(tintColor ?? .primary)
                }
            }
        }
    }

    @MainActor
    private func renderCircularPNG(_ sample: WatchComplicationSample, bundle: Bundle) throws -> Data {
        let view = ZStack {
            Color.black
            WatchCircularComplication(sample: sample, assetBundle: bundle)
                .padding(3)
        }
        .frame(width: 50, height: 50)
        .environment(\.colorScheme, .dark)
        return try renderViewPNG(view)
    }

    @MainActor
    private func renderViewPNG<V: View>(_ view: V) throws -> Data {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        let image = try XCTUnwrap(renderer.uiImage)
        return try XCTUnwrap(image.pngData())
    }

    private func snapshot(
        accountID: String = "cursor.team",
        providerName: String = "Cursor",
        metricID: String,
        fraction: Double,
        at now: Date
    ) -> WatchDashboardSnapshot {
        WatchDashboardSnapshot(
            generatedAt: now,
            refreshIntervalSeconds: 300,
            accounts: [
                WatchAccountSnapshot(
                    id: accountID,
                    providerName: providerName,
                    accountLabel: "Team",
                    fetchedAt: now,
                    metrics: [
                        WatchMetricSnapshot(
                            id: metricID,
                            label: "Total",
                            usedFraction: fraction,
                            remainingFraction: 1 - fraction,
                            exactValue: "\(Int(fraction * 100))%"
                        ),
                    ]
                ),
            ]
        )
    }
}
