import Darwin
import XCTest
@testable import CodexBarIOS

final class WidgetAccessGuardTests: XCTestCase {
    func testFutureProjectionDoesNotExpireActualGrantAndHeldEntryUsesActualTime() throws {
        let fixture = try WidgetAccessFixture()
        fixture.publish()
        let configuration = CodexBarWidgetConfigurationIntent()
        let plan = fixture.loader.timelinePlan(configuration: configuration)
        let held = plan.entry
        XCTAssertFalse(held.isProLocked)
        XCTAssertEqual(plan.expirationEntry?.date, Date(timeIntervalSince1970: 1_100))
        XCTAssertTrue(try XCTUnwrap(plan.expirationEntry).isProLocked)
        XCTAssertFalse(held.isProLocked, "Prerendering a future entry must not observe its future date")
        XCTAssertFalse(fixture.loader.timelinePlan(configuration: configuration).entry.isProLocked)
        let bytes = fixture.defaults.data(forKey: "widgetUsageSnapshot")
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertTrue(held.isProLocked)
        fixture.advance(wall: 1_050, continuous: 610)
        XCTAssertTrue(held.isProLocked)
        XCTAssertTrue(fixture.loader.timelinePlan(configuration: configuration).entry.isProLocked)
        XCTAssertEqual(fixture.defaults.data(forKey: "widgetUsageSnapshot"), bytes)
    }

    func testContinuousElapsedTimeExpiresWithoutAnyReadAtBoundaryAndMapsTimelineAfterRollback() throws {
        let fixture = try WidgetAccessFixture()
        fixture.publish()
        let held = fixture.loader.timelinePlan(configuration: CodexBarWidgetConfigurationIntent()).entry
        fixture.advance(wall: 950, continuous: 550)
        let plan = fixture.loader.timelinePlan(configuration: CodexBarWidgetConfigurationIntent())
        XCTAssertFalse(plan.entry.isProLocked)
        XCTAssertEqual(plan.expirationEntry?.date, Date(timeIntervalSince1970: 1_000), "Only 50 elapsed seconds remain")
        fixture.advance(wall: 960, continuous: 601)
        XCTAssertTrue(held.isProLocked)
        XCTAssertTrue(plan.entry.isProLocked)
    }

    func testColdReloadAndOrdinaryRepublishAfterRebootCannotUndoObservedExpiry() throws {
        let fixture = try WidgetAccessFixture()
        let first = fixture.publish()
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertNil(fixture.context.effectiveDate(for: first))
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        let cold = WidgetAccessGuard(directory: fixture.directory)
        XCTAssertNil(cold.effectiveDate(for: try XCTUnwrap(first.accessPublication), sample: fixture.sample))
        let repeated = fixture.publish(generation: first.accessPublication?.verificationGeneration)
        XCTAssertNotEqual(repeated.accessPublication?.id, first.accessPublication?.id)
        XCTAssertNil(fixture.context.effectiveDate(for: repeated), "Same signed grant stays expired even if phone's older cache grants it")
        XCTAssertEqual(repeated.results, first.results)
    }

    func testHealthyCrossBootReadMatchesCanonicalClockPolicyAndKeepsItsFloor() throws {
        let fixture = try WidgetAccessFixture()
        let first = fixture.publish()
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        let canonical = fixture.anchor.effectiveDate(at: fixture.sample)
        XCTAssertEqual(canonical, Date(timeIntervalSince1970: 1_050))
        XCTAssertEqual(fixture.context.effectiveDate(for: first), canonical)
        fixture.advance(wall: 1_040, continuous: 2, boot: "boot-C")
        XCTAssertNil(fixture.context.effectiveDate(for: first), "A different boot cannot go below the durable observed floor")
    }

    func testNewVerifiedSameDeadlineRenewalAndPermanentGrantRecoverWithoutOldEntryInterference() throws {
        let fixture = try WidgetAccessFixture()
        let first = fixture.publish()
        let retained = fixture.loader.timelinePlan(configuration: CodexBarWidgetConfigurationIntent()).entry
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertTrue(retained.isProLocked)
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        let second = fixture.publish(anchor: fixture.recoveredAnchor())
        XCTAssertNotNil(fixture.context.effectiveDate(for: second))
        XCTAssertNil(fixture.context.effectiveDate(for: first))
        XCTAssertTrue(retained.isProLocked)
        XCTAssertNotNil(fixture.context.effectiveDate(for: second), "Old entries cannot damage the new accepted grant")
        fixture.advance(wall: 1_100, continuous: 60, boot: "boot-B")
        XCTAssertNil(fixture.context.effectiveDate(for: second))
        let renewal = fixture.publish(deadline: 1_200, anchor: fixture.recoveredAnchor(signedAt: 1_090))
        XCTAssertNotNil(fixture.context.effectiveDate(for: renewal))
        let permanent = fixture.publish(deadline: nil)
        XCTAssertNotNil(fixture.context.effectiveDate(for: permanent))
        XCTAssertNil(fixture.context.effectiveDate(for: renewal))
    }

    func testStampedDenialFencesLegacyPermanentHeldEntry() throws {
        let fixture = try WidgetAccessFixture()
        let legacy = CodexBarWidgetSnapshot(generatedAt: fixture.sample.wallDate, results: .init(), isProLocked: false)
        XCTAssertNotNil(fixture.context.effectiveDate(for: legacy))
        fixture.publish(locked: true)
        XCTAssertNil(fixture.context.effectiveDate(for: legacy))
    }

    func testLegacyPermanentEntryCannotReopenWhenCurrentSnapshotIsMissingOrCorruptAfterDenial() throws {
        let fixture = try WidgetAccessFixture()
        let legacy = CodexBarWidgetSnapshot(generatedAt: fixture.sample.wallDate, results: [], isProLocked: false)
        XCTAssertNotNil(fixture.context.effectiveDate(for: legacy))
        fixture.publish(locked: true)
        fixture.defaults.removeObject(forKey: "widgetUsageSnapshot")
        XCTAssertNil(fixture.context.effectiveDate(for: legacy))
        fixture.defaults.set(Data("corrupt".utf8), forKey: "widgetUsageSnapshot")
        XCTAssertNil(fixture.context.effectiveDate(for: legacy))
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("widget-pro-access.json"))
        XCTAssertNil(fixture.context.effectiveDate(for: legacy), "The durable publication marker survives observation invalidation")
    }

    func testEveryPersistenceOperationFailingDeniesSameBootButCannotPromiseUnrecordedExpiryAfterReboot() throws {
        let fixture = try WidgetAccessFixture()
        let snapshot = fixture.publish()
        let publication = try XCTUnwrap(snapshot.accessPublication)
        func unavailableStorage() -> WidgetAccessGuard {
            WidgetAccessGuard(
                directory: fixture.directory, write: { _, _ in throw CocoaError(.fileWriteNoPermission) },
                invalidate: { _ in throw CocoaError(.fileWriteNoPermission) }
            )
        }
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertNil(unavailableStorage().effectiveDate(for: publication, sample: fixture.sample))
        fixture.advance(wall: 1_050, continuous: 610)
        XCTAssertNil(unavailableStorage().effectiveDate(for: publication, sample: fixture.sample))
        // No expiry or newer floor reached disk. A later healthy boot cannot recover
        // that lost evidence; canonical offline policy still permits its saved floor.
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        XCTAssertEqual(fixture.store.effectiveDate(for: publication, sample: fixture.sample), Date(timeIntervalSince1970: 1_050))
    }

    func testMalformedOrMissingObservationCannotBeInitializedByCachedSnapshot() throws {
        let fixture = try WidgetAccessFixture()
        let snapshot = fixture.publish()
        let publication = try XCTUnwrap(snapshot.accessPublication)
        let url = fixture.directory.appendingPathComponent("widget-pro-access.json")
        try Data("broken record".utf8).write(to: url)
        XCTAssertNil(fixture.context.effectiveDate(for: snapshot))
        XCTAssertFalse(fixture.store.publish(publication, locked: false, anchor: fixture.anchor, replacing: publication, sample: fixture.sample))
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(fixture.context.effectiveDate(for: snapshot))
        XCTAssertFalse(fixture.store.publish(publication, locked: false, anchor: fixture.anchor, replacing: publication, sample: fixture.sample))
        XCTAssertNil(WidgetAccessGuard(directory: nil).effectiveDate(for: publication, sample: fixture.sample))
    }

    func testFailedExpiryWriteInvalidatesAndColdRollbackCannotReinstallCachedGrant() throws {
        let fixture = try WidgetAccessFixture()
        let snapshot = fixture.publish()
        let publication = try XCTUnwrap(snapshot.accessPublication)
        let failing = WidgetAccessGuard(directory: fixture.directory, write: { _, _ in throw CocoaError(.fileWriteUnknown) })
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertNil(failing.effectiveDate(for: publication, sample: fixture.sample))
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        let cold = WidgetAccessGuard(directory: fixture.directory)
        XCTAssertNil(cold.effectiveDate(for: publication, sample: fixture.sample))
        XCTAssertFalse(cold.publish(publication, locked: false, anchor: fixture.anchor, replacing: publication, sample: fixture.sample))
        let recovered = fixture.publish(anchor: fixture.recoveredAnchor())
        XCTAssertNotNil(fixture.context.effectiveDate(for: recovered))
    }

    func testInterprocessLockPreventsOlderObserverOverwritingExpiryOrReplacement() async throws {
        let fixture = try WidgetAccessFixture()
        let snapshot = fixture.publish()
        let publication = try XCTUnwrap(snapshot.accessPublication)
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let blockedWriter = WidgetAccessGuard(directory: fixture.directory, write: { data, url in
            entered.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        })
        fixture.advance(wall: 1_005, continuous: 505)
        let oldSample = fixture.sample
        let pending = Task.detached { blockedWriter.effectiveDate(for: publication, sample: oldSample) }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertNil(fixture.store.effectiveDate(for: publication, sample: fixture.sample), "Concurrent read-modify-write fails closed while lock is held")
        resume.signal()
        _ = await pending.value
        XCTAssertNil(fixture.store.effectiveDate(for: publication, sample: fixture.sample))
        XCTAssertNil(fixture.store.effectiveDate(for: publication, sample: oldSample), "Older samples cannot erase the committed expiry")
        fixture.advance(wall: 1_050, continuous: 10, boot: "boot-B")
        let replacement = fixture.publish(anchor: fixture.recoveredAnchor())
        XCTAssertNil(fixture.store.effectiveDate(for: publication, sample: oldSample))
        XCTAssertNotNil(fixture.context.effectiveDate(for: replacement))
    }

    func testInvalidAnchorAndNonfiniteClockCannotEstablishFiniteAccess() throws {
        let fixture = try WidgetAccessFixture()
        let snapshot = fixture.publish()
        let publication = try XCTUnwrap(snapshot.accessPublication)
        for counter in [-1, .nan, .infinity] {
            let sample = ProEntitlementClockSample(wallDate: fixture.sample.wallDate, continuousSeconds: counter, continuityID: "boot-A")
            XCTAssertNil(fixture.store.effectiveDate(for: publication, sample: sample))
        }
        let invalidAnchor = ProEntitlementClockAnchor(
            anchorDate: Date(timeIntervalSince1970: 1_000), continuousSeconds: .nan, continuityID: "boot-A", latestSignedAt: Date(timeIntervalSince1970: 950)
        )
        let invalid = fixture.publish(anchor: invalidAnchor)
        XCTAssertNil(fixture.context.effectiveDate(for: invalid))
    }

    func testUnchangedPublishSkipsRewritingMarkerAndObservationFiles() throws {
        let fixture = try WidgetAccessFixture()
        let writeCounts = LockedWriteCounter()
        let countedGuard = WidgetAccessGuard(
            directory: fixture.directory,
            write: { data, url in
                writeCounts.recordObservationWrite()
                try data.write(to: url, options: .atomic)
            },
            writeMarker: { data, url in
                writeCounts.recordMarkerWrite()
                try data.write(to: url, options: .atomic)
            }
        )

        let permanent = WidgetAccessPublication(finiteGrant: nil, verificationGeneration: nil)
        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: nil, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(writeCounts.markerWrites, 1)
        XCTAssertEqual(writeCounts.observationWrites, 1)

        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: permanent, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(writeCounts.markerWrites, 1, "Unchanged publish must not rewrite the marker file")
        XCTAssertEqual(writeCounts.observationWrites, 1, "Unchanged publish must not rewrite the observation file")

        XCTAssertNotNil(countedGuard.effectiveDate(for: permanent, sample: fixture.sample))
        XCTAssertEqual(writeCounts.observationWrites, 1, "Permanent widget read must not write")

        let finite = WidgetAccessPublication(
            finiteGrant: .init(deadline: Date(timeIntervalSince1970: 1_100), signedAt: fixture.anchor.latestSignedAt),
            verificationGeneration: UUID()
        )
        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                finite, locked: false, anchor: fixture.anchor, replacing: permanent, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(writeCounts.markerWrites, 2)
        XCTAssertEqual(writeCounts.observationWrites, 2)

        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                finite, locked: false, anchor: fixture.anchor, replacing: finite, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(writeCounts.markerWrites, 2, "Unchanged finite history must not rewrite the marker file")
        XCTAssertEqual(writeCounts.observationWrites, 2, "Unchanged finite observation must not rewrite the observation file")

        fixture.advance(wall: 1_005, continuous: 505)
        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                finite, locked: false, anchor: fixture.anchor, replacing: finite, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(writeCounts.markerWrites, 2, "Advancing clock on same grant must not rewrite the marker file")
        XCTAssertEqual(writeCounts.observationWrites, 3, "Advancing clock updates the observation checkpoint")

        fixture.advance(wall: 1_100, continuous: 600)
        XCTAssertNil(countedGuard.effectiveDate(for: finite, sample: fixture.sample))
        let writesAfterExpiry = writeCounts.observationWrites
        XCTAssertNil(countedGuard.effectiveDate(for: finite, sample: fixture.sample))
        XCTAssertEqual(
            writeCounts.observationWrites,
            writesAfterExpiry,
            "Repeated reads of an already-expired grant must not rewrite disk"
        )
    }

    func testLockAndBackgroundTaskProtectorAreReleasedOnEveryPathIncludingErrors() throws {
        let fixture = try WidgetAccessFixture()
        let lockURL = fixture.directory.appendingPathComponent("widget-pro-access.lock")
        let tracker = LockedProtectorTracker(lockURL: lockURL)
        let protector = WidgetAccessBackgroundTaskProtector {
            tracker.begin()
        }

        func assertLockIsFree(file: StaticString = #filePath, line: UInt = #line) {
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            XCTAssertGreaterThanOrEqual(descriptor, 0, file: file, line: line)
            defer { close(descriptor) }
            XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0, "Lock must be released", file: file, line: line)
            _ = flock(descriptor, LOCK_UN)
        }

        let permanent = WidgetAccessPublication(finiteGrant: nil, verificationGeneration: nil)

        // 1. Success path
        let succeeding = WidgetAccessGuard(directory: fixture.directory, backgroundTaskProtector: protector)
        XCTAssertEqual(
            succeeding.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: nil, sample: fixture.sample
            ),
            .installed
        )
        XCTAssertEqual(tracker.beginCount, 1)
        XCTAssertEqual(tracker.endCount, 1)
        XCTAssertTrue(tracker.lockWasFreeOnEveryEnd)
        assertLockIsFree()

        // 2. Observation write error path
        let failingWrite = WidgetAccessGuard(
            directory: fixture.directory,
            write: { _, _ in throw CocoaError(.fileWriteUnknown) },
            backgroundTaskProtector: protector
        )
        let lockedPublication = WidgetAccessPublication(finiteGrant: nil, verificationGeneration: nil)
        XCTAssertEqual(
            failingWrite.publishWithOutcome(
                lockedPublication, locked: true, anchor: nil, replacing: permanent, sample: fixture.sample
            ),
            .denied
        )
        XCTAssertEqual(tracker.beginCount, 2)
        XCTAssertEqual(tracker.endCount, 2)
        XCTAssertTrue(tracker.lockWasFreeOnEveryEnd)
        assertLockIsFree()

        // 3. Marker write error path
        try? FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("widget-pro-access.was-published"))
        let failingMarker = WidgetAccessGuard(
            directory: fixture.directory,
            writeMarker: { _, _ in throw CocoaError(.fileWriteUnknown) },
            backgroundTaskProtector: protector
        )
        XCTAssertEqual(
            failingMarker.publishWithOutcome(
                lockedPublication, locked: true, anchor: nil, replacing: nil, sample: fixture.sample
            ),
            .denied
        )
        XCTAssertEqual(tracker.beginCount, 3)
        XCTAssertEqual(tracker.endCount, 3)
        XCTAssertTrue(tracker.lockWasFreeOnEveryEnd)
        assertLockIsFree()

        // 4. Refused background task assertion defers without acquiring lock or writing
        let refusedGuard = WidgetAccessGuard(
            directory: fixture.directory,
            write: { _, _ in XCTFail("Must not write when background task assertion is refused") },
            writeMarker: { _, _ in XCTFail("Must not write marker when background task assertion is refused") },
            backgroundTaskProtector: WidgetAccessBackgroundTaskProtector { nil }
        )
        XCTAssertEqual(
            refusedGuard.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: nil, sample: fixture.sample
            ),
            .deferred
        )
        assertLockIsFree()

        // 5. External lock contention defers and still ends background task
        let externalDescriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        XCTAssertGreaterThanOrEqual(externalDescriptor, 0)
        defer {
            _ = flock(externalDescriptor, LOCK_UN)
            close(externalDescriptor)
        }
        XCTAssertEqual(flock(externalDescriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(
            succeeding.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: nil, sample: fixture.sample
            ),
            .deferred
        )
        XCTAssertEqual(tracker.beginCount, 4)
        XCTAssertEqual(tracker.endCount, 4)
    }

    @MainActor
    func testWidgetSnapshotCoordinatorDefersWhenBackgroundedAndRetriesWhenActive() async throws {
        let suiteName = "WidgetAccessGuardTests.\(#function).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: defaults
        )
        let configuration = try XCTUnwrap(store.addAccount(for: .codex))
        let service = UsageRefreshService(providers: [])
        var publishCount = 0
        var settingsCount = 0

        let coordinator = WidgetSnapshotCoordinator(
            refreshService: service,
            configurationStore: store,
            publishSnapshot: { _, _ in publishCount += 1 },
            publishSettings: { _ in settingsCount += 1 },
            isAppBackgrounded: { false }
        )

        coordinator.setApplicationBackgrounded(true)
        store.updateDashboardCardOrder([configuration.id])
        store.updateWidgetRefreshInterval(.oneHour)
        await Task.yield()
        XCTAssertEqual(publishCount, 0, "Snapshot publish must be deferred while backgrounded")
        XCTAssertEqual(settingsCount, 0, "Settings publish must be deferred while backgrounded")

        coordinator.setApplicationBackgrounded(false)
        await Task.yield()
        XCTAssertEqual(publishCount, 1, "Deferred snapshot publish must retry when app becomes active")
        XCTAssertEqual(settingsCount, 1, "Deferred settings publish must retry when app becomes active")
        withExtendedLifetime(coordinator) {}
    }

    @MainActor
    func testPublishInBackgroundRunsOffMainThread() async throws {
        let fixture = try WidgetAccessFixture()
        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: fixture.defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: fixture.defaults
        )
        let threadRecorder = LockedThreadRecorder()
        let observedGuard = WidgetAccessGuard(
            directory: fixture.directory,
            write: { data, url in
                threadRecorder.record(isMainThread: Thread.isMainThread)
                try data.write(to: url, options: .atomic)
            }
        )
        let completion = expectation(description: "Background widget publish completes")
        var observedOutcome: WidgetAccessPublishOutcome?
        WidgetSnapshotPublisher.publishInBackground(
            results: [],
            configurationStore: store,
            access: SnapshotProAccess(isProLocked: false, proAccessEndsAt: nil),
            snapshotSuiteName: fixture.suiteName,
            accessGuard: observedGuard,
            now: fixture.sample.wallDate,
            accessSample: fixture.sample
        ) { outcome in
            observedOutcome = outcome
            completion.fulfill()
        }
        await fulfillment(of: [completion], timeout: 5)
        XCTAssertEqual(observedOutcome, .installed)
        XCTAssertEqual(threadRecorder.recordedIsMainThread, [false], "Widget disk I/O must run off the main thread")
        XCTAssertNotNil(fixture.snapshot.accessPublication)
    }

    func testBackgroundTaskExpirationWaitsUntilProtectedSectionEnds() throws {
        let hold = WidgetBackgroundTaskHold()
        XCTAssertTrue(hold.tryBeginProtectedSection())
        let finishedWaiting = DispatchSemaphore(value: 0)
        let drainedBox = LockedBoolBox()
        let waiter = Thread {
            drainedBox.set(hold.requestExpirationAndWait(timeout: 2.0))
            finishedWaiting.signal()
        }
        waiter.start()
        XCTAssertEqual(
            finishedWaiting.wait(timeout: .now() + 0.2),
            .timedOut,
            "Expiration must not finish while the locked section is still protected"
        )
        XCTAssertTrue(hold.isExpirationRequested)
        XCTAssertFalse(hold.isEnded)
        hold.endProtectedSection()
        XCTAssertEqual(finishedWaiting.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(drainedBox.value)
        XCTAssertTrue(hold.markEnded())
        XCTAssertFalse(hold.markEnded(), "Ending the assertion stays idempotent")
    }

    func testBackgroundTaskExpirationEndsImmediatelyWhenNoSectionIsProtected() {
        let hold = WidgetBackgroundTaskHold()
        XCTAssertTrue(hold.requestExpirationAndWait(timeout: 2.0))
        XCTAssertTrue(hold.isExpirationRequested)
        XCTAssertFalse(hold.hasProtectedSection)
        XCTAssertFalse(
            hold.tryBeginProtectedSection(),
            "Queued work must not enter a locked section after expiration was requested"
        )
    }

    func testBackgroundTaskExpirationWaitTimesOutCleanlyWhenSectionDoesNotEnd() {
        let hold = WidgetBackgroundTaskHold()
        XCTAssertTrue(hold.tryBeginProtectedSection())
        let drained = hold.requestExpirationAndWait(timeout: 0.05)
        XCTAssertFalse(drained, "Expiration wait must be bounded instead of blocking the main thread indefinitely")
        hold.endProtectedSection()
    }

    func testMissingDirectoryReturnsDeniedInsteadOfDeferred() {
        let unavailableGuard = WidgetAccessGuard(directory: nil)
        let permanent = WidgetAccessPublication(finiteGrant: nil, verificationGeneration: nil)
        XCTAssertEqual(
            unavailableGuard.publishWithOutcome(
                permanent, locked: false, anchor: nil, replacing: nil, sample: ProEntitlementClockSample(
                    wallDate: Date(timeIntervalSince1970: 1_000),
                    continuousSeconds: 500,
                    continuityID: "boot"
                )
            ),
            .denied,
            "A permanently missing App Group directory must return .denied, not trap retries with .deferred"
        )
    }

    func testUnchangedFiniteEffectiveDateSkipsRewrite() throws {
        let fixture = try WidgetAccessFixture()
        let writeCounts = LockedWriteCounter()
        let countedGuard = WidgetAccessGuard(
            directory: fixture.directory,
            write: { data, url in
                writeCounts.recordObservationWrite()
                try data.write(to: url, options: .atomic)
            },
            writeMarker: { data, url in
                writeCounts.recordMarkerWrite()
                try data.write(to: url, options: .atomic)
            }
        )
        let finite = WidgetAccessPublication(
            finiteGrant: .init(deadline: Date(timeIntervalSince1970: 1_100), signedAt: fixture.anchor.latestSignedAt),
            verificationGeneration: UUID()
        )
        XCTAssertEqual(
            countedGuard.publishWithOutcome(
                finite, locked: false, anchor: fixture.anchor, replacing: nil, sample: fixture.sample
            ),
            .installed
        )
        let writesAfterPublish = writeCounts.observationWrites
        XCTAssertNotNil(countedGuard.effectiveDate(for: finite, sample: fixture.sample))
        XCTAssertEqual(
            writeCounts.observationWrites,
            writesAfterPublish,
            "Reading an active finite grant at the same clock sample must not rewrite disk"
        )
    }

    @MainActor
    func testDeferredRetriesStopAfterCapAndStaleDeferredOutcomeIsIgnored() async throws {
        let suiteName = "WidgetAccessGuardTests.\(#function).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: defaults
        )
        let service = UsageRefreshService(providers: [])
        var publishCount = 0
        var coordinator: WidgetSnapshotCoordinator?
        coordinator = WidgetSnapshotCoordinator(
            refreshService: service,
            configurationStore: store,
            publishSnapshot: { _, _ in
                publishCount += 1
                coordinator?.handleSnapshotPublishOutcome(.deferred)
            },
            isAppBackgrounded: { false },
            deferredRetryDelay: { _ in .milliseconds(15) }
        )

        coordinator?.publishCurrentSnapshot()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(publishCount, 5, "Initial publish plus 4 capped active retries must stop polling")

        // A stale deferred outcome from an older generation must not schedule another retry.
        let countBeforeStale = publishCount
        coordinator?.handleSnapshotPublishOutcome(.installed)
        coordinator?.handleSnapshotPublishOutcome(.deferred, generation: 0)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(publishCount, countBeforeStale)
        withExtendedLifetime(coordinator) {}
    }

    @MainActor
    func testDeferredSnapshotPublishRetriesWhileAppStaysActive() async throws {
        let suiteName = "WidgetAccessGuardTests.\(#function).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: defaults
        )
        let service = UsageRefreshService(providers: [])
        var publishCount = 0
        let coordinator = WidgetSnapshotCoordinator(
            refreshService: service,
            configurationStore: store,
            publishSnapshot: { _, _ in publishCount += 1 },
            isAppBackgrounded: { false },
            deferredRetryDelay: { _ in .milliseconds(40) }
        )

        coordinator.handleSnapshotPublishOutcome(.deferred)
        XCTAssertEqual(publishCount, 0, "A deferred publish must not retry immediately in a busy loop")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(publishCount, 1, "A publish deferred while active must retry without a background cycle")

        coordinator.handleSnapshotPublishOutcome(.installed)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(publishCount, 1, "A successful publish must not schedule another retry")
        withExtendedLifetime(coordinator) {}
    }

    @MainActor
    func testDeferredSettingsPublishRetriesWhileAppStaysActive() async throws {
        let suiteName = "WidgetAccessGuardTests.\(#function).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: defaults
        )
        let service = UsageRefreshService(providers: [])
        var settingsCount = 0
        let coordinator = WidgetSnapshotCoordinator(
            refreshService: service,
            configurationStore: store,
            publishSettings: { _ in settingsCount += 1 },
            isAppBackgrounded: { false },
            deferredRetryDelay: { _ in .milliseconds(40) }
        )

        coordinator.handleSettingsPublishOutcome(.deferred)
        XCTAssertEqual(settingsCount, 0, "A deferred settings publish must not retry immediately")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(settingsCount, 1, "Settings deferred while active, including a refused background task, must retry")
        withExtendedLifetime(coordinator) {}
    }

    @MainActor
    func testDeferredPublishWhileBackgroundedWaitsForActivationInsteadOfRetrying() async throws {
        let suiteName = "WidgetAccessGuardTests.\(#function).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ProviderConfigurationStore(
            initialPlanAccess: .unrestricted,
            defaults: defaults,
            secretStore: EmptySecretStore(),
            widgetSnapshotDefaults: defaults
        )
        let service = UsageRefreshService(providers: [])
        var publishCount = 0
        let coordinator = WidgetSnapshotCoordinator(
            refreshService: service,
            configurationStore: store,
            publishSnapshot: { _, _ in publishCount += 1 },
            isAppBackgrounded: { false },
            deferredRetryDelay: { _ in .milliseconds(30) }
        )

        coordinator.setApplicationBackgrounded(true)
        coordinator.handleSnapshotPublishOutcome(.deferred)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(publishCount, 0, "A deferral while backgrounded must not publish until the app is active")
        coordinator.setApplicationBackgrounded(false)
        await Task.yield()
        XCTAssertEqual(publishCount, 1)
        withExtendedLifetime(coordinator) {}
    }
}

private final class LockedWriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var markerCount = 0
    private var observationCount = 0

    var markerWrites: Int {
        lock.lock()
        defer { lock.unlock() }
        return markerCount
    }

    var observationWrites: Int {
        lock.lock()
        defer { lock.unlock() }
        return observationCount
    }

    func recordMarkerWrite() {
        lock.lock()
        markerCount += 1
        lock.unlock()
    }

    func recordObservationWrite() {
        lock.lock()
        observationCount += 1
        lock.unlock()
    }
}

private final class LockedProtectorTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let lockURL: URL
    private var begins = 0
    private var ends = 0
    private var lockAlwaysFreeOnEnd = true

    init(lockURL: URL) {
        self.lockURL = lockURL
    }

    var beginCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return begins
    }

    var endCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ends
    }

    var lockWasFreeOnEveryEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lockAlwaysFreeOnEnd
    }

    func begin() -> (@Sendable () -> Void) {
        lock.lock()
        begins += 1
        lock.unlock()
        return { [self] in
            var free = true
            let descriptor = open(self.lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            if descriptor >= 0 {
                if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                    _ = flock(descriptor, LOCK_UN)
                } else {
                    free = false
                }
                close(descriptor)
            }
            self.lock.lock()
            self.ends += 1
            if !free { self.lockAlwaysFreeOnEnd = false }
            self.lock.unlock()
        }
    }
}

private final class LockedThreadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    var recordedIsMainThread: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func record(isMainThread: Bool) {
        lock.lock()
        values.append(isMainThread)
        lock.unlock()
    }
}

private final class LockedBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set(_ newValue: Bool) {
        lock.lock()
        flag = newValue
        lock.unlock()
    }
}
