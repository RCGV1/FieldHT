import Combine
#if targetEnvironment(simulator)
import ActivityKit
import UIKit
#endif
import CoreLocation
import Foundation
import XCTest
@testable import FieldHT

@MainActor
final class SatelliteTrackingTests: XCTestCase {
    #if targetEnvironment(simulator)
    func testSatelliteScreenAndActivitySymbols() {
        for name in ["globe.americas", "globe.americas.fill"] {
            XCTAssertNotNil(UIImage(systemName: name), name)
        }
    }

    func testReceiveOnlyActivityRoundTripAndInvalidSamples() throws {
        let vm = SatelliteTrackingViewModel()
        vm.selectedSatelliteId = 43017
        vm.selectedAzimuth = 359.8
        vm.selectedElevation = 42.1
        vm.selectedRangeKm = 1000.5
        vm.dopplerRxMHz = 145.9563
        let now = Date(timeIntervalSince1970: 1700000000)
        let sample = try XCTUnwrap(vm.makeLiveActivityState(now: now))
        let state = SatelliteTrackingAttributes.ContentState(from: sample)
        XCTAssertEqual(state.azDeg, 0)
        XCTAssertEqual(state.rangeKm, 1001)
        XCTAssertEqual(state.rxMHzX1000, 145956)
        XCTAssertNil(state.txMHzX1000)
        XCTAssertEqual(state.transmitLabel, "RX only")
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(SatelliteTrackingAttributes.ContentState.self, from: data), state)
        vm.dopplerTxMHz = 435.0034
        vm.selectedAzimuth = -1
        let twoWay = try XCTUnwrap(vm.makeLiveActivityState(now: now))
        XCTAssertEqual(twoWay.azDeg, 359)
        XCTAssertEqual(SatelliteTrackingAttributes.ContentState(from: twoWay).transmitLabel, "TX 435.003")
        for invalid in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            vm.selectedAzimuth = invalid
            XCTAssertNil(vm.makeLiveActivityState(now: now))
        }
        vm.selectedAzimuth = 30
        vm.dopplerRxMHz = .nan
        XCTAssertNil(vm.makeLiveActivityState(now: now))
    }

    func testImmediateSatelliteRestartKeepsReplacementLiveActivity() async throws {
        let manager = SatelliteLiveActivityManager.shared
        try XCTSkipUnless(manager.isSupported, "Live Activities disabled on this simulator")
        try XCTSkipIf(!Activity<SatelliteTrackingAttributes>.activities.isEmpty, "Another session is active")
        let sample = SatelliteActivityState(name: "ISS", azDeg: 33, elDeg: 21, rangeKm: 800,
            dopplerShiftHz: 3404, rxMHzX1000: 145803, txMHzX1000: 145987,
            source: "Cache", countdown: "In range now, ends in 1m 05s", updatedAtUnix: Int(Date().timeIntervalSince1970))
        XCTAssertTrue(manager.start(satId: 25544, initialState: sample))
        let vm = SatelliteTrackingViewModel()
        vm.stopTracking()
        var next = sample
        next.name = "SECOND"
        XCTAssertTrue(manager.start(satId: 12345, initialState: next))
        try await Task.sleep(for: .milliseconds(550))
        let active = Activity<SatelliteTrackingAttributes>.activities.filter { $0.activityState == .active }
        XCTAssertEqual(active.map { $0.attributes.satId }, [12345])
        XCTAssertEqual(active.first?.content.state.name, "SECOND")
        XCTAssertNotNil(active.first?.content.staleDate)
        next.elDeg = 30
        manager.update(state: next, minIntervalSeconds: 0)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(active.first?.content.state.elDeg, 30)
        await manager.end()?.value
    }
    #endif

    func testSatelliteCatalogFindsAnAliasThatDoesNotMatchTheDisplayName() {
        let viewModel = SatelliteTrackingViewModel()
        XCTAssertTrue(viewModel.catalogFavorites.contains { $0.id == 25_544 && $0.name == "ISS" })

        let alias = SatelliteTrackingViewModel.searchScore(name: "ISS (ZARYA)", aliases: "RS0ISS", id: 25_544, query: "rs0iss")
        let unrelated = SatelliteTrackingViewModel.searchScore(name: "ISS (ZARYA)", aliases: "RS0ISS", id: 25_544, query: "AO-91")
        let exactID = SatelliteTrackingViewModel.searchScore(name: "ISS (ZARYA)", aliases: "RS0ISS", id: 25_544, query: "25544")
        XCTAssertGreaterThan(alias, 0)
        XCTAssertLessThanOrEqual(unrelated, 0)
        XCTAssertGreaterThan(exactID, alias)
    }

    func testLocationAuthorizationRequiresAnExplicitGrant() {
        let vm = SatelliteTrackingViewModel()
        for status in [CLAuthorizationStatus.notDetermined, .restricted, .denied] {
            vm.locationAuthorization = status
            XCTAssertFalse(vm.isLocationAuthorized)
        }
        for status in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways] {
            vm.locationAuthorization = status
            XCTAssertTrue(vm.isLocationAuthorized)
        }
    }

    func testPassStateChangesAtStartAndImmediatelyAtEnd() {
        let pass = SatelliteTrackingViewModel.Pass(startUTC: 1_110, maxEl: 62, maxUTC: 1_410, endUTC: 1_700)
        XCTAssertEqual(pass.phase(at: Date(timeIntervalSince1970: 0)), .upcoming)
        XCTAssertEqual(pass.phase(at: Date(timeIntervalSince1970: 1_109.999)), .upcoming)
        XCTAssertEqual(pass.phase(at: Date(timeIntervalSince1970: 1_110)), .active)
        XCTAssertEqual(pass.phase(at: Date(timeIntervalSince1970: 1_699.999)), .active)
        XCTAssertEqual(pass.phase(at: Date(timeIntervalSince1970: 1_700)), .ended)
    }

    func testPassDeadlineExcludesEndedPassAndRetainsNextPrediction() async {
        let vm = SatelliteTrackingViewModel()
        let id = 25_544
        vm.selectedSatelliteId = id
        vm.locationAuthorization = .authorizedWhenInUse
        vm.observerLocation = CLLocation(latitude: 37, longitude: -122)
        let now = Int(Date().timeIntervalSince1970)
        let ended = SatelliteTrackingViewModel.Pass(startUTC: now - 500, maxEl: 56, maxUTC: now - 200, endUTC: now)
        let upcoming = SatelliteTrackingViewModel.Pass(startUTC: now + 300, maxEl: 40, maxUTC: now + 600, endUTC: now + 900)
        vm.favoriteSatellites = [.init(id: id, name: "ISS", footprintLat: 0, footprintLng: 0,
                                       altitudeKm: nil, elevationDeg: nil)]
        vm.cachePasses([ended, upcoming], for: id)
        XCTAssertEqual(vm.selectedPassDeadline, now)
        XCTAssertEqual(vm.selectedPasses, [upcoming])
        let boundary = Date(timeIntervalSince1970: TimeInterval(now))
        XCTAssertEqual(vm.trackingCountdownText(now: boundary), "In range in 5m 00s")
        await vm.refreshAfterSelectedPass()
        XCTAssertEqual(vm.selectedPassDeadline, upcoming.endUTC)
        XCTAssertEqual(vm.favoriteSatellites.first?.passes, [upcoming])
        XCTAssertEqual(vm.nowSoonSatellites.first?.passes, [upcoming])
        XCTAssertFalse(vm.isLoadingPasses)
    }

    func testCancelledPassDeadlineLeavesPredictionUntouched() async {
        let vm = SatelliteTrackingViewModel()
        vm.selectedSatelliteId = 25_544
        let now = Int(Date().timeIntervalSince1970)
        let active = SatelliteTrackingViewModel.Pass(startUTC: now - 60, maxEl: 56, maxUTC: now + 90, endUTC: now + 240)
        vm.cachePasses([active], for: 25_544)
        let waiting = Task { await vm.refreshAfterSelectedPass() }
        waiting.cancel()
        await waiting.value
        XCTAssertEqual(vm.selectedPasses, [active])
        XCTAssertEqual(vm.selectedPassDeadline, active.endUTC)
        XCTAssertFalse(vm.isLoadingPasses)
    }

    func testRadioRetuneRequiresACompleteFrequencyPlanForTheSelection() {
        let viewModel = SatelliteTrackingViewModel()
        XCTAssertFalse(viewModel.canApplyFrequencyPlan)
        viewModel.selectedSatelliteId = 25_544
        viewModel.nominalRxMHz = 437.8
        viewModel.nominalTxMHz = 0
        XCTAssertFalse(viewModel.canApplyFrequencyPlan)
        viewModel.nominalTxMHz = 145.99
        viewModel.isLoadingFrequencies = true
        XCTAssertFalse(viewModel.canApplyFrequencyPlan)
        viewModel.isLoadingFrequencies = false
        XCTAssertTrue(viewModel.canApplyFrequencyPlan)
    }

    func testResumedFrequencyFetchIgnoresTheCancelledResponse() async throws {
        let firstStarted = expectation(description: "Initial catalog request")
        let secondStarted = expectation(description: "Catalog request after returning")
        var requests: [CheckedContinuation<[SatNogTransmitter], any Error>] = []
        let vm = SatelliteTrackingViewModel(satnogs: SatNogDBClient(), fetchTransmitters: { id in
            XCTAssertEqual(id, 43_017)
            return try await withCheckedThrowingContinuation { continuation in
                requests.append(continuation)
                (requests.count == 1 ? firstStarted : secondStarted).fulfill()
            }
        })
        let options = try JSONDecoder().decode([SatNogTransmitter].self, from: Data("""
            [{"uuid":"new-plan","description":"FM","mode":"FM","norad_cat_id":43017,
              "downlink_low":145960000,"uplink_low":435250000}]
            """.utf8))
        vm.selectedSatelliteId = 43_017
        vm.nominalRxMHz = 0
        vm.nominalTxMHz = 0
        vm.retryFrequencyFetch()
        await fulfillment(of: [firstStarted], timeout: 2)
        vm.stop()
        XCTAssertFalse(vm.isLoadingFrequencies)
        vm.resumeFrequencyFetchIfNeeded()
        await fulfillment(of: [secondStarted], timeout: 2)
        XCTAssertTrue(vm.isLoadingFrequencies)
        XCTAssertFalse(vm.canApplyFrequencyPlan)
        guard requests.count == 2 else {
            for request in requests { request.resume(returning: []) }
            return XCTFail("Expected an initial request and a resumed request")
        }
        let finished = expectation(description: "Resumed catalog request finishes")
        let loading = vm.$isLoadingFrequencies.dropFirst().filter { !$0 }.prefix(1).sink { _ in
            finished.fulfill()
        }
        requests[0].resume(returning: [])
        requests[1].resume(returning: options)
        await fulfillment(of: [finished], timeout: 2)
        withExtendedLifetime(loading) {}
        XCTAssertNil(vm.frequencyErrorMessage)
        XCTAssertEqual(vm.nominalRxMHz, 145.96, accuracy: 0.00001)
        XCTAssertEqual(vm.nominalTxMHz, 435.25, accuracy: 0.00001)
        XCTAssertTrue(vm.canApplyFrequencyPlan)
    }

    func testReceiveOnlyPlanShowsDownlinkCorrectionWithoutAnUplink() {
        let vm = SatelliteTrackingViewModel()
        vm.selectedSatelliteId = 43_017
        vm.nominalRxMHz = 145.96
        vm.nominalTxMHz = 0
        vm.rangeRateMetersPerSecond = 7_500
        vm.scheduleFreqModeParameterSync(radioManager: RadioManager(restoreSavedRadio: false))

        XCTAssertNotNil(vm.dopplerRxMHz)
        XCTAssertLessThan(vm.dopplerRxMHz ?? .infinity, vm.nominalRxMHz)
        XCTAssertNil(vm.dopplerTxMHz)
        XCTAssertFalse(vm.canApplyFrequencyPlan)
    }

    func testDopplerCorrectionSignsAndHertzAcrossSyntheticPass() throws {
        let samples: [(Double, Int, Int)] = [
            (-7_500, 435_010_883, 144_996_372),
            (0, 435_000_000, 145_000_000),
            (7_500, 434_989_117, 145_003_628)
        ]
        for (expectedRate, expectedRX, expectedTX) in samples {
            let positions = (0..<3).map { second in
                OfflineSatPosition(latDeg: 0, lonDeg: 0, altKm: 500, azDeg: 0, elDeg: 0,
                                   slantRangeKm: 1_000 + expectedRate * Double(second - 1) / 1_000,
                                   timestamp: 1_000 + second)
            }
            let rate = try XCTUnwrap(Doppler.estimateRangeRateMetersPerSecond(positions: positions))
            XCTAssertEqual(rate, expectedRate, accuracy: 0.0001)
            let result = Doppler.correction(nominalRxHz: 435_000_000, nominalTxHz: 145_000_000,
                                            rangeRateMetersPerSecond: rate)
            XCTAssertEqual(Int(result.rxCorrectedHz.rounded()), expectedRX)
            XCTAssertEqual(Int(result.txCorrectedHz.rounded()), expectedTX)
        }
    }

    func testRangeRateIsCenteredOnDisplayedSample() throws {
        let positions = [1_008.0, 1_000.0, 1_008.0].enumerated().map { second, range in
            OfflineSatPosition(latDeg: 0, lonDeg: 0, altKm: 500, azDeg: 0, elDeg: 0,
                               slantRangeKm: range, timestamp: 1_000 + second)
        }
        let rate = try XCTUnwrap(Doppler.estimateRangeRateMetersPerSecond(positions: positions))
        XCTAssertEqual(rate, 0, accuracy: 0.0001)
    }

    func testFixedEpochISSPositionsAndPassPeaksFollowRequestedTime() async throws {
        let dayOne = try XCTUnwrap(ISO8601DateFormatter().date(from: "2018-01-01T00:00:00Z"))
        let epoch = dayOne.addingTimeInterval((39.95265046 - 1) * 86_400)
        let record = TLERecord(noradId: 25_544, name: "ISS (ZARYA)",
                               line1: "1 25544U 98067A   18039.95265046  .00001678  00000-0  32659-4 0  9999",
                               line2: "2 25544  51.6426 297.9871 0003401  86.7895 100.1959 15.54072469 98577",
                               fetchedAtUnix: epoch.timeIntervalSince1970)
        let seed = try OfflineTLEPropagator.positions(tle: record, observer: CLLocation(latitude: 0, longitude: 0),
                                                       start: epoch, seconds: 1)[0]
        let observer = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: seed.latDeg, longitude: seed.lonDeg),
            altitude: -20, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: epoch
        )
        let lead = epoch.addingTimeInterval(-300)
        let early = try OfflineTLEPropagator.positions(tle: record, observer: observer, start: lead, seconds: 1)[0]
        let peak = try OfflineTLEPropagator.positionsSampled(tle: record, observer: observer, start: epoch,
                                                            seconds: 1, stepSeconds: 1)[0]
        XCTAssertEqual(peak.timestamp - early.timestamp, 300)
        XCTAssertGreaterThan(peak.elDeg, 89)
        XCTAssertLessThan(early.elDeg, 20)
        XCTAssertGreaterThan(peak.slantRangeKm, 350)
        XCTAssertLessThan(peak.slantRangeKm, 500)

        let overhead = try await SatPassPredictor.nextPass(tle: record, observer: observer, days: 1,
                                                            minElevation: 5, start: lead)
        let pass = try XCTUnwrap(overhead)
        XCTAssertGreaterThan(pass.maxEl, 89)
        XCTAssertLessThanOrEqual(abs(pass.maxUTC - Int(epoch.timeIntervalSince1970)), 10)
        XCTAssertLessThan(pass.startUTC, pass.maxUTC)
        XCTAssertGreaterThan(pass.endUTC, pass.maxUTC)

        let later = try await SatPassPredictor.nextPass(tle: record, observer: observer, days: 1,
                                                        minElevation: 5, start: epoch.addingTimeInterval(1_200))
        let followingPass = try XCTUnwrap(later)
        XCTAssertLessThan(followingPass.maxEl, pass.maxEl)
        XCTAssertGreaterThanOrEqual(followingPass.maxUTC, followingPass.startUTC)
        XCTAssertLessThan(followingPass.maxUTC, followingPass.endUTC)
    }
}
