import Foundation
import XCTest

@testable import NativeCrashNormalizer

/// The files of the hang watch, from discovery to whose report the hang is.
final class HangLifeCycleTests: XCTestCase {
    private final class FakeSource: DiagnosticSource {
        var handler: (([NativeDiagnosticReport]) -> Void)?

        func start(_ handler: @escaping ([NativeDiagnosticReport]) -> Void) { self.handler = handler }
    }

    private final class Clock {
        private let lock = NSLock()
        private var value: Int64 = 1_790_344_000_000

        var now: Int64 {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    /// A disk that takes no new inbox record while it is full.
    private final class Disk: FileManager {
        var isFull = false

        override func createDirectory(
            at url: URL,
            withIntermediateDirectories createIntermediates: Bool,
            attributes: [FileAttributeKey: Any]? = nil
        ) throws {
            if isFull { throw CocoaError(.fileWriteOutOfSpace) }
            try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
        }
    }

    /// One process: its collector, driven as the plugin drives it.
    private final class Process {
        let run: RunInfo
        let source = FakeSource()
        let main = FakeMainThread()
        let disk = Disk()
        let collector: NativeCrashCollector
        private let clock: Clock
        private(set) var arrivals = 0

        init(_ run: RunInfo, root: URL, clock: Clock) {
            self.run = run
            self.clock = clock
            var arrived: (Int) -> Void = { _ in }
            collector = NativeCrashCollector(
                source: source,
                run: run,
                openStore: { [disk] in try NativeCrashStore(rootDirectory: root, fileManager: disk) },
                inAppBinaryNames: { [] },
                clock: { clock.now },
                mainThread: main.mainThread,
                onArrivals: { arrived($0) }
            )
            arrived = { [weak self] in self?.arrivals += $0 }
            collector.activate()
            drain()
        }

        func start(hangs: Bool = true, engineId: String = "ui") {
            collector.start(CaptureOptions(strict: false, hangs: hangs, diskWrites: false), engineId: engineId) { _ in }
            drain()
        }

        func stop(engineId: String = "ui") {
            collector.stop(engineId: engineId) {}
            drain()
        }

        func foreground(_ foreground: Bool = true) {
            collector.setForeground(foreground)
            drain()
        }

        func pass(_ ms: Int64) {
            main.pass(ms)
            clock.now += ms
        }

        func ticks(_ count: Int) {
            for _ in 0..<count {
                pass(HangWatch.tickIntervalMs)
                main.runScheduled()
            }
        }

        /// Ticks of a main thread that answers.
        func idle(_ count: Int) {
            for _ in 0..<count {
                ticks(1)
                answer()
            }
        }

        /// The main thread stops answering for [ms]; the watch finds it.
        func hang(_ ms: Int64) { ticks(Int(ms / HangWatch.tickIntervalMs) + 1) }

        func answer() {
            main.answer()
            drain()
        }

        func deliver(_ reports: NativeDiagnosticReport...) {
            source.handler?(reports)
            drain()
        }

        func claim() -> [[String: Any]] {
            var claimed: [[String: Any]] = []
            collector.claim(max: 20) { claimed = $0 }
            drain()
            return claimed
        }

        /// Claims and delivers what there is.
        func deliverAll() -> [[String: Any]] {
            let claimed = claim()
            claimed.forEach(settle)
            return claimed
        }

        func settle(_ record: [String: Any]) {
            collector.settle(recordId: record["recordId"] as? String ?? "", delivered: true) {}
            drain()
        }

        func disable() {
            collector.disable {}
            drain()
        }

        /// Waits for everything the collector's queue was given before.
        private func drain() {
            let done = DispatchSemaphore(value: 0)
            collector.settle(recordId: "", delivered: false) { done.signal() }
            done.wait()
        }
    }

    private var base: URL!
    private let clock = Clock()
    private var processes = 0
    private let hour: Int64 = 60 * 60 * 1000

    private var root: URL { base.appendingPathComponent("noticebird_native", isDirectory: true) }
    private var v1: URL { root.appendingPathComponent("v1", isDirectory: true) }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("HangLifeCycleTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func process(pid: Int64? = nil, build: String = "7") -> Process {
        processes += 1
        let letter = String(processes, radix: 16)
        let run = RunInfo(
            runId: String(repeating: letter, count: 32),
            pid: pid ?? Int64(100 + processes),
            startedAtMs: clock.now,
            appVersion: "1.0",
            appBuild: build,
            debugBuild: false
        )
        return Process(run, root: root, clock: clock)
    }

    private func started(pid: Int64? = nil, build: String = "7") -> Process {
        let process = process(pid: pid, build: build)
        process.start()
        process.foreground()
        return process
    }

    /// A process that ended in a hang of [ms].
    private func hung(pid: Int64? = nil, _ ms: Int64 = 3000) -> Process {
        let process = started(pid: pid)
        process.hang(ms)
        return process
    }

    private func report(_ kind: DiagnosticKind = .crash, pid: Int64?, build: String = "7", durationMs: Double? = nil,
                        at occurredAtMs: Int64? = nil) -> NativeDiagnosticReport {
        var meta: [String: Any] = ["appBuildVersion": build, "appVersion": "1.0"]
        meta["pid"] = pid
        let json = try? JSONSerialization.data(withJSONObject: ["diagnosticMetaData": meta])
        return NativeDiagnosticReport(
            kind: kind,
            occurredAtMs: occurredAtMs ?? clock.now,
            json: json ?? Data(),
            hangDurationMs: durationMs
        )
    }

    private func json(_ path: String) -> [String: JSONValue]? {
        (try? Data(contentsOf: v1.appendingPathComponent(path))).flatMap { JSONValue(parsing: $0) }?.objectValue
    }

    private func marker(_ process: Process) -> OpenHangFile? {
        json("runs/\(process.run.runId)/hang.json").flatMap { OpenHangFile(json: .object($0)) }
    }

    private func inbox() -> [[String: JSONValue]] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: v1.appendingPathComponent("inbox").path)) ?? []
        return names.sorted().compactMap { json("inbox/\($0)") }
    }

    private func files(of process: Process) -> [String] {
        let path = v1.appendingPathComponent("runs/\(process.run.runId)").path
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    // MARK: - While the run lives

    func testAHangTheAppLivedThroughWaitsForMetricKitWhichTakesItsPlace() throws {
        let process = started()
        process.ticks(1)
        let startedAt = clock.now
        process.ticks(4)
        XCTAssertEqual(marker(process)?.record.fields.durationMs, 2000)
        XCTAssertEqual(marker(process)?.reportable, true)
        process.ticks(2)
        XCTAssertEqual(marker(process)?.record.fields.durationMs, 3000)
        process.pass(250)
        process.answer()

        XCTAssertNil(marker(process))
        let waiting = try XCTUnwrap(inbox().first)
        XCTAssertEqual(waiting["awaitsSystemReport"], .bool(true))
        XCTAssertEqual(waiting["source"], .string("hangWatch"))
        XCTAssertEqual(waiting["occurredAtMs"], .integer(startedAt))
        XCTAssertEqual(waiting["durationMs"], .integer(3250))
        XCTAssertTrue(process.claim().isEmpty)
        XCTAssertEqual(process.arrivals, 0)

        // MetricKit tells it during the same run, a little longer.
        process.deliver(report(.hang, pid: process.run.pid, durationMs: 3600))
        XCTAssertEqual(process.arrivals, 1)
        let claimed = process.claim()
        XCTAssertEqual(claimed.count, 1)
        XCTAssertEqual(claimed[0]["source"] as? String, "metricKit")
        XCTAssertEqual(claimed[0]["runId"] as? String, process.run.runId)
        XCTAssertNil(claimed[0]["awaitsSystemReport"])
    }

    func testAMetricKitHangOfAnotherProcessOrLengthIsItsOwnReport() {
        let process = started()
        process.hang(3000)
        process.answer()
        process.deliver(
            report(.hang, pid: 9, durationMs: 3000),
            report(.hang, pid: process.run.pid, durationMs: 9000),
            report(.hang, pid: process.run.pid, durationMs: 1999)
        )
        let records = inbox()
        XCTAssertEqual(records.filter { $0["source"] == .string("metricKit") }.count, 2, "none under two seconds")
        XCTAssertTrue(records.allSatisfy { $0["source"] == .string("hangWatch") || $0["runId"] == nil })
        XCTAssertEqual(records.count, 3)
    }

    func testWithoutAProcessAMetricKitHangIsOnlyTheOneItCanBe() {
        let process = started()
        for _ in 0..<2 {
            process.hang(3000)
            process.answer()
        }
        process.deliver(report(.hang, pid: nil, durationMs: 3000))
        XCTAssertEqual(inbox().count, 3, "it may be either")
        process.hang(9000)
        process.answer()
        process.deliver(report(.hang, pid: nil, durationMs: 9000))
        let matched = inbox().filter { $0["source"] == .string("metricKit") && $0["runId"] != nil }
        XCTAssertEqual(matched.map { $0["durationMs"] }, [.integer(9000)])
        XCTAssertEqual(inbox().count, 4)
    }

    func testNothingIsWatchedInTheBackgroundWithoutHangsOrBeforeAStart() {
        let never = process()
        never.foreground()
        never.hang(5000)
        XCTAssertNil(json("state.json"))

        let background = process()
        background.start()
        background.hang(5000)
        let off = process()
        off.start(hangs: false)
        off.foreground()
        off.hang(5000)
        for process in [never, background, off] {
            XCTAssertEqual(process.main.pingCount, 0)
            XCTAssertEqual(process.main.scheduledCount, 0)
        }
        XCTAssertEqual(files(of: background), ["run.json"])
        XCTAssertEqual(files(of: off), ["run.json"])
    }

    func testGoingToTheBackgroundEndsTheHangAndTheTicks() {
        let process = hung()
        process.foreground(false)
        XCTAssertNil(marker(process))
        XCTAssertEqual(inbox().count, 1)
        process.answer()
        process.hang(5000)
        XCTAssertEqual(process.main.scheduledCount, 0)
        XCTAssertEqual(inbox().count, 1)

        process.foreground()
        process.foreground()
        XCTAssertEqual(process.main.scheduledCount, 1, "one tick at a time")
    }

    func testTurningHangsOffOrDisablingDropsWhatWasMeasured() {
        let off = hung()
        off.start(hangs: false)
        off.answer()
        off.hang(5000)
        XCTAssertEqual(files(of: off), ["alive.json", "run.json"])
        XCTAssertTrue(inbox().isEmpty)

        let disabled = hung()
        disabled.disable()
        disabled.answer()
        disabled.hang(6000)
        XCTAssertNil(json("runs/\(disabled.run.runId)/run.json"))
        XCTAssertTrue(files(of: disabled).isEmpty)
        XCTAssertTrue(inbox().isEmpty)
        XCTAssertEqual(json("state.json"), ["version": .integer(1), "enabled": .bool(false)])
    }

    func testAfterTheLastEnginesStopNothingIsWatchedUntilAStart() {
        let process = started()
        process.start(engineId: "other")
        process.stop()
        process.idle(1)
        XCTAssertEqual(process.main.scheduledCount, 1, "the other engine still wants the watch")

        process.stop(engineId: "other")
        let pings = process.main.pingCount
        let alive = json("runs/\(process.run.runId)/alive.json")
        process.hang(6000)
        XCTAssertEqual(process.main.pingCount, pings)
        XCTAssertEqual(process.main.scheduledCount, 0)
        XCTAssertEqual(json("runs/\(process.run.runId)/alive.json"), alive)
        XCTAssertNil(marker(process))
        XCTAssertTrue(inbox().isEmpty)

        process.start()
        process.hang(3000)
        XCTAssertNotNil(marker(process), "a new start watches again")
    }

    func testStopEndsAnOpenHangAsLivedThroughAndKeepsTheReportsACrashAfterItIncluded() {
        let process = hung()
        process.stop()
        process.answer()
        XCTAssertNil(marker(process))
        XCTAssertEqual(inbox().map { $0["source"] }, [.string("hangWatch")])
        XCTAssertEqual(json("state.json")?["hangs"], .bool(true))

        let next = started()
        next.deliver(report(pid: process.run.pid))
        XCTAssertEqual(next.claim().map { $0["kind"] as? String }, ["crash"])
        XCTAssertEqual(inbox().count, 2)
    }

    func testAHangTheInboxCannotTakeStaysForTheNextStart() {
        let process = hung()
        process.disk.isFull = true
        process.answer()
        XCTAssertTrue(inbox().isEmpty)
        XCTAssertNotNil(marker(process))

        // Its grace is over, and the disk is full again.
        let next = started()
        clock.now += 24 * hour
        next.disk.isFull = true
        next.deliver(report(pid: 77))
        XCTAssertTrue(inbox().isEmpty)
        XCTAssertNotNil(marker(process))

        XCTAssertEqual(started().deliverAll().map { $0["runId"] as? String }, [process.run.runId])
        XCTAssertNil(marker(process))
        XCTAssertTrue(started().claim().isEmpty, "told once")
    }

    func testAMetricKitHangTheInboxCannotTakeLeavesTheWatchedOne() {
        let recovered = started()
        recovered.hang(3000)
        recovered.answer()
        let open = hung()
        let next = started()
        next.disk.isFull = true
        next.deliver(
            report(.hang, pid: recovered.run.pid, durationMs: 3400),
            report(.hang, pid: open.run.pid, durationMs: 3400)
        )
        XCTAssertEqual(marker(open)?.reportable, true)

        clock.now += 24 * hour
        let claimed = started().claim()
        XCTAssertEqual(claimed.map { $0["source"] as? String }, ["hangWatch", "hangWatch"])
        XCTAssertEqual(Set(claimed.map { $0["runId"] as? String }), [recovered.run.runId, open.run.runId])
    }

    func testAnAppKilledWhileAMetricKitHangTakesTheWatchedOnesPlaceReportsItOnce() throws {
        let recovered = started()
        recovered.hang(3000)
        recovered.answer()
        let open = hung()
        let waiting = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: v1.appendingPathComponent("inbox").path).first)
        let paths = ["inbox/\(waiting)", "runs/\(open.run.runId)/hang.json"].map(v1.appendingPathComponent)
        let before = try paths.map { try Data(contentsOf: $0) }
        started().deliver(
            report(.hang, pid: recovered.run.pid, durationMs: 3400),
            report(.hang, pid: open.run.pid, durationMs: 3400)
        )
        // Killed once the inbox had MetricKit's reports, before anything else.
        for (path, data) in zip(paths, before) { try data.write(to: path) }

        let told = started().deliverAll()
        XCTAssertEqual(told.map { $0["source"] as? String }, ["metricKit", "metricKit"])
        XCTAssertEqual(Set(told.map { $0["runId"] as? String }), [recovered.run.runId, open.run.runId])
        clock.now += 24 * hour
        XCTAssertTrue(started().claim().isEmpty, "told once")
        XCTAssertNil(marker(open))
    }

    func testAHangMetricKitToldIsNotToldAgainWhenThatCouldNotBeNotedAtOnce() throws {
        for settledByTheSameRun in [true, false] {
            let open = hung()
            let next = started()
            let blocked = v1.appendingPathComponent("runs/\(open.run.runId)/hang.json.tmp")
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
            next.deliver(report(.hang, pid: open.run.pid, durationMs: 3400))
            XCTAssertEqual(marker(open)?.reportable, true)
            let told = next.claim()
            XCTAssertEqual(told.map { $0["source"] as? String }, ["metricKit"])
            try FileManager.default.removeItem(at: blocked)

            if settledByTheSameRun {
                next.settle(told[0])
            } else {
                started().settle(told[0])
            }
            XCTAssertEqual(marker(open)?.reportable, false)
            if settledByTheSameRun {
                let last = started()
                last.deliver(report(pid: open.run.pid))
                XCTAssertNotNil(last.deliverAll().first?["mainThreadHang"], "it is still the crash's")
            }
            clock.now += 24 * hour
            XCTAssertTrue(started().claim().isEmpty, "told once")
            XCTAssertNil(marker(open))
        }
    }

    func testAMetricKitHangCostsAFullInboxNoOtherReport() {
        let process = started()
        process.hang(3000)
        process.answer()
        let pid = process.run.pid
        for index in 0..<19 {
            process.deliver(report(.hang, pid: 1, durationMs: 5000, at: clock.now - 1000 + Int64(index)))
        }
        XCTAssertEqual(inbox().count, 20)
        process.deliver(report(.hang, pid: pid, durationMs: 3000))
        XCTAssertEqual(inbox().count, 20)
        XCTAssertEqual(inbox().filter { $0["pid"] == .integer(1) }.count, 19)
        XCTAssertEqual(inbox().filter { $0["pid"] == .integer(pid) }.map { $0["source"] }, [.string("metricKit")])
    }

    func testASecondEnginesStartNeitherRestartsTheWatchNorSettlesItsOwnHang() {
        let process = started()
        process.ticks(1)
        let startedAt = clock.now
        process.ticks(4)
        process.start()
        process.ticks(2)
        XCTAssertEqual(marker(process)?.record.occurredAtMs, startedAt)
        XCTAssertEqual(marker(process)?.record.fields.durationMs, 3000)
        XCTAssertTrue(inbox().isEmpty)
    }

    func testTheSignOfLifeIsTheWallClockOfTheLastBeatAndMakesNoDirectory() throws {
        let process = started()
        process.ticks(1)
        let first = clock.now
        let path = "runs/\(process.run.runId)/alive.json"
        XCTAssertEqual(json(path), ["version": .integer(1), "aliveAtMs": .integer(first)])
        process.ticks(9)
        XCTAssertEqual(json(path)?["aliveAtMs"], .integer(first))
        process.ticks(1)
        XCTAssertEqual(json(path)?["aliveAtMs"], .integer(clock.now))

        try FileManager.default.removeItem(at: v1.appendingPathComponent("runs/\(process.run.runId)"))
        process.ticks(20)
        XCTAssertTrue(files(of: process).isEmpty)
    }

    // MARK: - At the next start

    func testTheCrashOfTheRunTakesItsOpenHang() throws {
        let process = hung()
        let open = try XCTUnwrap(marker(process)).record
        let next = started()
        XCTAssertNotNil(marker(process), "MetricKit gets its time")
        // MetricKit dates it by its period, before the run.
        next.deliver(report(pid: process.run.pid, at: process.run.startedAtMs - hour))

        XCTAssertEqual(inbox().map { $0["mainThreadHang"] }, [
            .object(["startedAtMs": .integer(open.occurredAtMs), "durationMs": .integer(3000)])
        ])
        let claimed = next.deliverAll()
        XCTAssertEqual(claimed.map { $0["runId"] as? String }, [process.run.runId])
        XCTAssertNotNil(claimed[0]["mainThreadHang"])
        XCTAssertNil(marker(process))

        clock.now += 48 * hour
        XCTAssertTrue(started().claim().isEmpty, "told once")
    }

    func testOfSeveralRunsWithTheProcessTheOneInAHangIsTheCrashs() {
        let process = hung(pid: 42)
        let later = started(pid: 42)
        later.idle(20)
        let next = started(pid: 43)
        next.deliver(report(pid: 42))
        XCTAssertEqual(next.claim().first?["runId"] as? String, process.run.runId)
    }

    func testAnOpenHangIsOfOneCrashOnlyAndOfItsOwnBuild() {
        let process = hung(pid: 42)
        let next = started()
        next.deliver(report(pid: 42, build: "6"), report(pid: 77))
        XCTAssertTrue(inbox().allSatisfy { $0["mainThreadHang"] == nil })
        next.deliver(report(pid: 42, at: clock.now - 2), report(pid: 42, at: clock.now - 1))
        XCTAssertEqual(inbox().filter { $0["mainThreadHang"] != nil }.count, 1)
        XCTAssertNil(marker(process))
    }

    func testWithoutAProcessACrashIsOnlyTheOneRunItCanBe() {
        let first = hung()
        let second = started()
        second.idle(4)
        let last = started()
        // Both earlier runs ended after this time, so it may be either.
        last.deliver(report(pid: nil, at: first.run.startedAtMs - 1))
        XCTAssertNotNil(marker(first))
        // The first was over before this one, and the second was in no hang.
        last.deliver(report(pid: nil, at: second.run.startedAtMs + 1))
        XCTAssertNotNil(marker(first))
        XCTAssertTrue(last.deliverAll().allSatisfy { $0["runId"] == nil })

        let hungLast = hung()
        let next = started()
        next.deliver(report(pid: nil, at: hungLast.run.startedAtMs + 1))
        let crashes = next.claim().filter { $0["kind"] as? String == "crash" }
        XCTAssertEqual(crashes.map { $0["runId"] as? String }, [hungLast.run.runId])
        XCTAssertNil(marker(hungLast))
    }

    func testWithoutAReportTheOpenHangBecomesItsOwnAfterADay() throws {
        let process = hung()
        let open = try XCTUnwrap(marker(process)).record
        clock.now += 72 * hour
        XCTAssertTrue(started().claim().isEmpty, "the day starts with the run after it")

        clock.now += 24 * hour - 1
        XCTAssertTrue(started().claim().isEmpty)
        clock.now += 1
        let next = started()
        let claimed = next.claim()
        XCTAssertEqual(claimed.map { $0["recordId"] as? String }, [open.recordId])
        XCTAssertEqual(claimed[0]["source"] as? String, "hangWatch")
        XCTAssertNil(marker(process))

        // MetricKit's hang is the late report of the same one; its crash comes
        // without the hang.
        next.settle(claimed[0])
        next.deliver(report(.hang, pid: process.run.pid, durationMs: 3400), report(pid: process.run.pid))
        let late = next.claim()
        XCTAssertEqual(late.map { $0["kind"] as? String }, ["crash"])
        XCTAssertNil(late[0]["mainThreadHang"])
    }

    func testALateReportOfAHangHandedOutIsLeftOutForGood() throws {
        let process = started()
        process.hang(3000)
        process.answer()
        _ = started()
        clock.now += 24 * hour
        let next = started()
        XCTAssertEqual(next.claim().count, 1)
        let late = report(.hang, pid: process.run.pid, durationMs: 3000)
        next.deliver(late)
        XCTAssertEqual(inbox().count, 1)
        // Delivered again, it is known.
        next.deliver(late)
        XCTAssertEqual(inbox().count, 1)
    }

    func testAMetricKitHangOfTheOpenHangLeavesItForACrashOnly() {
        let process = hung()
        let next = started()
        next.deliver(report(.hang, pid: process.run.pid, durationMs: 3200))
        XCTAssertEqual(next.deliverAll().first?["runId"] as? String, process.run.runId)
        XCTAssertEqual(marker(process)?.reportable, false)

        clock.now += 24 * hour
        XCTAssertTrue(started().claim().isEmpty)
        XCTAssertNil(marker(process))
    }

    func testAFullLedgerEndsTheGraceWhileTheRunIsStillThere() {
        let process = hung()
        for _ in 0..<3 { XCTAssertTrue(started().claim().isEmpty) }
        let fifth = started()
        XCTAssertEqual(fifth.claim().count, 1)
        XCTAssertFalse(files(of: process).isEmpty)
        _ = started()
        XCTAssertTrue(files(of: process).isEmpty)
    }

    func testAnAppKilledBetweenTheRecordAndTheFilesRemovalReportsTheHangOnce() throws {
        let process = hung()
        process.answer()
        let recorded = try XCTUnwrap(inbox().first)
        let store = try NativeCrashStore(rootDirectory: root)
        var plain = recorded
        plain["awaitsSystemReport"] = nil
        let record = try XCTUnwrap(NativeCrashRecord(json: .object(plain)))
        try store.writeHang(process.run.runId, OpenHangFile(record: record, reportable: true))

        let next = started()
        XCTAssertNil(marker(process))
        next.deliver(report(pid: process.run.pid))
        XCTAssertNil(next.deliverAll().first?["mainThreadHang"], "the app lived through it")
        clock.now += 24 * hour
        XCTAssertEqual(started().claim().map { $0["source"] as? String }, ["hangWatch"])
    }

    func testATornFileCostsOnlyItself() throws {
        let torn = hung()
        let whole = hung()
        try Data(#"{"version":1,"rec"#.utf8).write(to: v1.appendingPathComponent("runs/\(torn.run.runId)/hang.json"))
        try Data("{".utf8).write(to: v1.appendingPathComponent("runs/\(whole.run.runId)/hang.json.tmp"))
        _ = started()
        clock.now += 24 * hour
        XCTAssertEqual(started().claim().map { $0["runId"] as? String }, [whole.run.runId])
        XCTAssertFalse(files(of: torn).contains("hang.json"))
        XCTAssertNotNil(json("runs/\(torn.run.runId)/run.json"))
    }

    func testAfterThreeReportsARunsHangIsOnlyACrashs() {
        let process = started()
        for _ in 0..<4 {
            process.hang(2000)
            process.answer()
        }
        process.hang(2000)
        XCTAssertEqual(marker(process)?.reportable, false)
        XCTAssertEqual(inbox().count, 3)
        _ = started()
        clock.now += 24 * hour
        XCTAssertEqual(started().claim().count, 3)
        XCTAssertNil(marker(process))
    }

    func testWithHangsOffTheOpenHangIsACrashsOrNobodys() {
        let crashed = hung()
        let swiped = hung()
        let next = process()
        next.start(hangs: false)
        next.deliver(report(pid: crashed.run.pid))
        XCTAssertNotNil(next.deliverAll().first?["mainThreadHang"])
        clock.now += 24 * hour
        let last = process()
        last.start(hangs: false)
        XCTAssertTrue(last.claim().isEmpty)
        XCTAssertNil(marker(swiped))
    }
}
