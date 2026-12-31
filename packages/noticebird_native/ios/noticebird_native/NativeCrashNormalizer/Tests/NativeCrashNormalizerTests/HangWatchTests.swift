import XCTest

@testable import NativeCrashNormalizer

/// The decisions of the hang watch, over a clock the test moves.
final class HangWatchTests: XCTestCase {
    private var watch = HangWatch()
    private var now: Int64 = 10_000
    private var wall: Int64 = 1_790_344_000_000

    private func tick(after ms: Int64 = HangWatch.tickIntervalMs) -> HangWatch.Tick {
        now += ms
        wall += ms
        return watch.tick(nowMs: now, wallMs: wall)
    }

    private func ping() throws -> Int { try XCTUnwrap(tick().ping) }

    /// The ticks of a main thread that does not answer, until one finds it.
    private func hangUntilFound() throws -> HangWatch.OpenHang {
        for _ in 0..<100 {
            if let hang = tick().hang { return hang }
        }
        return try XCTUnwrap(nil, "no hang found")
    }

    func testAMainThreadThatAnswersIsPingedEachTickAndNeverHangs() throws {
        for _ in 0..<20 {
            let tick = tick()
            XCTAssertNil(tick.hang)
            XCTAssertNil(watch.answered(try XCTUnwrap(tick.ping), nowMs: now + 499))
        }
    }

    func testAPingUnansweredForTwoSecondsIsAHangThatBeganWhenItWasSent() throws {
        let id = try ping()
        let startedAt = wall
        for _ in 0..<3 { XCTAssertNil(tick().hang) }
        XCTAssertEqual(tick().hang, .init(startedAtMs: startedAt, durationMs: 2000, reportable: true))
        XCTAssertNil(tick().hang, "told once a second")
        XCTAssertEqual(tick().hang, .init(startedAtMs: startedAt, durationMs: 3000, reportable: true))
        XCTAssertEqual(
            watch.answered(id, nowMs: now + 250),
            .init(startedAtMs: startedAt, durationMs: 3250, reported: true)
        )
        XCTAssertNotNil(tick().ping, "the next tick asks again")
    }

    func testAnAnswerBeforeATickFindsItLateIsNoHang() throws {
        let id = try ping()
        for _ in 0..<3 { _ = tick() }
        XCTAssertNil(watch.answered(id, nowMs: now + 400))
    }

    func testAnAnswerUnderTheThresholdToldAfterTheDiscoveryReportsNothing() throws {
        let id = try ping()
        let sentAt = now
        _ = try hangUntilFound()
        XCTAssertEqual(watch.answered(id, nowMs: sentAt + 1999)?.reported, false)
        // It took none of the run's reports.
        for _ in 0..<HangWatch.maxReports {
            let next = try ping()
            _ = try hangUntilFound()
            XCTAssertEqual(watch.answered(next, nowMs: now)?.reported, true)
        }
    }

    func testAProcessThatStoodStillIsNoHangAndIsAskedAgain() throws {
        let id = try ping()
        for _ in 0..<3 { _ = tick() }
        let after = tick(after: 3_600_000)
        XCTAssertNil(after.hang)
        XCTAssertNotNil(after.ping)
        XCTAssertNil(watch.answered(id, nowMs: now), "the forgotten ping")
        for _ in 0..<3 { XCTAssertNil(tick().hang) }
        XCTAssertEqual(tick().hang?.durationMs, 2000)
    }

    func testAnOpenHangDoesNotCountTheTimeItsProcessStoodStill() throws {
        let id = try ping()
        _ = try hangUntilFound()
        XCTAssertEqual(tick(after: 60_000).hang?.durationMs, 2000)
        _ = tick()
        XCTAssertEqual(tick().hang?.durationMs, 3000)
        // Stopped again, and answered before the tick after it.
        XCTAssertEqual(watch.answered(id, nowMs: now + 60_000)?.durationMs, 3000)
    }

    func testAWallClockThatJumpsChangesNoDuration() throws {
        _ = tick()
        let startedAt = wall
        wall -= 86_400_000
        XCTAssertEqual(try hangUntilFound(), .init(startedAtMs: startedAt, durationMs: 2000, reportable: true))
    }

    func testStoppingEndsAnOpenHangAndForgetsAPing() throws {
        let id = try ping()
        _ = try hangUntilFound()
        XCTAssertEqual(watch.stop(nowMs: now + 100)?.durationMs, 2100)
        XCTAssertNil(watch.answered(id, nowMs: now + 200))
        XCTAssertNil(watch.stop(nowMs: now + 300))

        let pending = try XCTUnwrap(tick(after: 100_000).ping)
        XCTAssertNil(watch.stop(nowMs: now))
        XCTAssertNil(watch.answered(pending, nowMs: now + 5000))
    }

    func testAfterThreeReportsAHangIsStillToldForACrashOnly() throws {
        for _ in 0..<HangWatch.maxReports {
            let id = try ping()
            XCTAssertTrue(try hangUntilFound().reportable)
            XCTAssertEqual(watch.answered(id, nowMs: now)?.reported, true)
        }
        let id = try ping()
        XCTAssertFalse(try hangUntilFound().reportable)
        XCTAssertEqual(watch.answered(id, nowMs: now)?.reported, false)
    }

    func testASignOfLifeIsDueAtTheFirstTickAndEveryFiveSecondsAlsoInAHang() {
        XCTAssertEqual((1...31).filter { _ in tick().alive }, [1, 11, 21, 31])
        _ = watch.stop(nowMs: now)
        XCTAssertTrue(tick().alive)
    }

    func testAHangIsNoLongerThanTheProtocolTakes() {
        var last: Int64 = 0
        for _ in 0..<1300 { last = tick().hang?.durationMs ?? last }
        XCTAssertEqual(last, NativeCrashRecord.maxHangDurationMs)
    }
}
