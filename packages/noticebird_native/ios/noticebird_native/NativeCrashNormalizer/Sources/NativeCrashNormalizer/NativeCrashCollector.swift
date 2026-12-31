import Dispatch
import Foundation

/// The process-wide collector (the native contract, "iOS"). Plugin
/// registration happens once per engine — the UI engine and every headless
/// background engine — but collection happens once per process: one run
/// record, one diagnostic subscriber, one store behind one serial queue.
///
/// Every completion and every arrival runs on that queue; the plugin hops to
/// the main thread. The hang watch ticks on that queue too, so it goes on
/// while the main thread hangs. Nothing here throws into the host: every store
/// operation is guarded, and a failure costs only the report or the reply it
/// was handling.
public final class NativeCrashCollector {
    let run: RunInfo
    private let source: DiagnosticSource
    private let openStore: () throws -> NativeCrashStore
    private let binaryNames: () -> Set<String>
    private let clock: () -> Int64
    private let mainThread: MainThread
    private let onArrivals: (Int) -> Void
    private let queue = DispatchQueue(label: "dev.noticebird.nativecrashes.collector", qos: .utility)

    private let activation = NSLock()
    private var activated = false

    /// Confined to `queue`.
    private var store: NativeCrashStore?
    private var cachedBinaryNames: Set<String>?
    private var hangWatch = HangWatch()
    private var foreground = false
    /// The engines that started and did not stop since.
    private var engines = Set<String>()
    /// Whether the hang watch's next tick is set.
    private var ticking = false

    /// This app's collector: a fresh run, the store in Application Support,
    /// the main bundle's binaries, the wall clock. [onArrivals] receives the
    /// number of records a delivery added to the inbox.
    public convenience init(source: DiagnosticSource, onArrivals: @escaping (Int) -> Void) {
        self.init(
            source: source,
            run: .current(),
            openStore: { try NativeCrashStore.inApplicationSupport() },
            inAppBinaryNames: { AppBundle.binaryNames() },
            clock: { epochMilliseconds(Date()) ?? 0 },
            mainThread: .live,
            onArrivals: onArrivals
        )
    }

    init(
        source: DiagnosticSource,
        run: RunInfo,
        openStore: @escaping () throws -> NativeCrashStore,
        inAppBinaryNames: @escaping () -> Set<String>,
        clock: @escaping () -> Int64,
        mainThread: MainThread,
        onArrivals: @escaping (Int) -> Void
    ) {
        self.source = source
        self.run = run
        self.openStore = openStore
        self.binaryNames = inAppBinaryNames
        self.clock = clock
        self.mainThread = mainThread
        self.onArrivals = onArrivals
    }

    /// At every plugin registration; only the first does anything. The
    /// store opens — and the run is registered with it — before the source
    /// starts, so a diagnostic delivered right away is handled after it, on
    /// the same queue.
    public func activate() {
        activation.lock()
        let first = !activated
        activated = true
        activation.unlock()
        guard first else { return }
        queue.async { [self] in
            _ = currentStore()
            keepTicking()
        }
        source.start { [weak self] reports in self?.receive(reports) }
    }

    // MARK: - Channel methods

    /// `start`: replies `{"runId", "directory"}`, or an empty map on failure.
    /// Until its `stop`, the engine [engineId] is one the hang watch runs for.
    public func start(_ options: CaptureOptions, engineId: String, completion: @escaping ([String: Any]) -> Void) {
        activate()
        queue.async { [self] in
            engines.insert(engineId)
            guard let store = currentStore() else { return completion([:]) }
            do {
                let settled = try store.start(options, run: run, nowMs: clock())
                if !options.hangs { stopWatch() }
                keepTicking()
                if settled > 0 { onArrivals(settled) }
                completion(["runId": run.runId, "directory": store.directory.path])
            } catch {
                completion([:])
            }
        }
    }

    /// `claim`: up to [max] records as channel maps, each leased.
    public func claim(max: Int, completion: @escaping ([[String: Any]]) -> Void) {
        queue.async { [self] in
            let records = currentStore()?.claim(max: max, nowMs: clock()) ?? []
            completion(records.map(\.channelValue))
        }
    }

    /// `settle`.
    public func settle(recordId: String, delivered: Bool, completion: @escaping () -> Void) {
        queue.async { [self] in
            do {
                try currentStore()?.settle(recordId: recordId, delivered: delivered, nowMs: clock())
            } catch {
                // An unsettled claim expires with its lease.
            }
            completion()
        }
    }

    /// `stop`: the engine [engineId] closed its client. On the main thread,
    /// which answers with it. After the last one the hang watch stops until a
    /// `start`, and an open hang ends as lived through; what the system
    /// reports is still recorded.
    public func stop(engineId: String, completion: @escaping () -> Void) {
        let atMs = mainThread.elapsedMs()
        queue.async { [self] in
            engines.remove(engineId)
            if engines.isEmpty {
                endHang(hangWatch.stop(nowMs: atMs))
                store?.stopWatching()
            }
            completion()
        }
    }

    /// `disable`.
    public func disable(completion: @escaping () -> Void) {
        queue.async { [self] in
            do {
                try currentStore()?.disable()
            } catch {
                // Whatever could not be deleted now is purged at the next
                // registration or disable.
            }
            stopWatch()
            completion()
        }
    }

    // MARK: - The hang watch

    /// The app came to the foreground or left it. On the main thread: leaving
    /// says that it answers, so it ends an open hang.
    public func setForeground(_ foreground: Bool) {
        let atMs = mainThread.elapsedMs()
        queue.async { [self] in
            self.foreground = foreground
            if foreground {
                keepTicking()
            } else {
                endHang(hangWatch.stop(nowMs: atMs))
            }
        }
    }

    private var isWatching: Bool { foreground && store?.watchesHangs == true }

    /// Sets the next tick while the watch runs.
    private func keepTicking() {
        guard isWatching, !ticking else { return }
        ticking = true
        mainThread.schedule(queue, HangWatch.tickIntervalMs) { [weak self] in self?.tick() }
    }

    private func tick() {
        ticking = false
        guard isWatching, let store else { return }
        defer { keepTicking() }
        let wallMs = clock()
        let tick = hangWatch.tick(nowMs: mainThread.elapsedMs(), wallMs: wallMs)
        if let ping = tick.ping {
            mainThread.ping { [weak self, mainThread, queue] in
                let atMs = mainThread.elapsedMs()
                queue.async { self?.answered(ping, atMs: atMs) }
            }
        }
        // A file that cannot be written costs only itself: the next tick
        // writes again.
        if tick.alive { try? store.writeAlive(run.runId, aliveAtMs: wallMs) }
        if let hang = tick.hang, let record = record(startedAtMs: hang.startedAtMs, durationMs: hang.durationMs) {
            try? store.writeHang(run.runId, OpenHangFile(record: record, reportable: hang.reportable))
        }
    }

    private func answered(_ ping: Int, atMs: Int64) {
        endHang(hangWatch.answered(ping, nowMs: atMs))
    }

    /// The app lived through its open hang: the hang is a record now, or
    /// nothing. The file holds the final record until the inbox has it, so an
    /// app killed in between, or an inbox that cannot take it, reports it
    /// later, as the same record.
    private func endHang(_ ended: HangWatch.EndedHang?) {
        guard let ended, let store, store.watchesHangs else { return }
        if ended.reported, let record = record(startedAtMs: ended.startedAtMs, durationMs: ended.durationMs) {
            try? store.writeHang(run.runId, OpenHangFile(record: record, reportable: true))
            guard store.addWatchedHang(record, nowMs: clock()) else { return }
        }
        store.deleteHang(run.runId)
    }

    /// The watch stops and what it was measuring is dropped.
    private func stopWatch() {
        _ = hangWatch.stop(nowMs: mainThread.elapsedMs())
        store?.deleteHang(run.runId)
    }

    /// A hang of this run as its record. It has no stack: stopping the main
    /// thread to walk it can leave the app waiting for a lock that thread
    /// holds, and MetricKit brings the stack of a hang the app lived through.
    private func record(startedAtMs: Int64, durationMs: Int64) -> NativeCrashRecord? {
        var fields = NativeCrashRecord.Fields(kind: .hang, source: .hangWatch, occurredAtMs: startedAtMs)
        fields.durationMs = durationMs
        fields.runId = run.runId
        fields.pid = run.pid
        fields.appVersion = run.appVersion
        fields.appBuild = run.appBuild
        fields.foreground = true
        return NativeCrashRecord(fields: fields)
    }

    // MARK: - Deliveries

    private func receive(_ reports: [NativeDiagnosticReport]) {
        queue.async { [self] in
            guard let store = currentStore() else { return }
            let added = store.ingest(reports, current: run.runId, inAppBinaryNames: inAppBinaryNames(), nowMs: clock())
            if added > 0 { onArrivals(added) }
        }
    }

    // MARK: - Queue-confined state

    /// The store, opened on first use. Opening registers this run with it,
    /// so the run is counted — and a dormant run records nothing — even when
    /// the store could only open after activation.
    private func currentStore() -> NativeCrashStore? {
        if let store { return store }
        guard let opened = try? openStore() else { return nil }
        store = opened
        do {
            try opened.registerProcess(run, nowMs: clock())
        } catch {
            // Unrecorded, the run's reports fall back to version matching.
        }
        return opened
    }

    private func inAppBinaryNames() -> Set<String> {
        if let cachedBinaryNames { return cachedBinaryNames }
        let names = binaryNames()
        cachedBinaryNames = names
        return names
    }
}

/// The main thread as the hang watch sees it, and the time it is measured in.
struct MainThread {
    /// A clock that never jumps and stands still while the device sleeps.
    var elapsedMs: () -> Int64
    /// Runs the work on the main thread as soon as it answers.
    var ping: (@escaping () -> Void) -> Void
    /// Runs the work on the queue after so many milliseconds.
    var schedule: (DispatchQueue, Int64, @escaping () -> Void) -> Void

    static let live = MainThread(
        elapsedMs: { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
        ping: { DispatchQueue.main.async(execute: $0) },
        schedule: { queue, afterMs, work in
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(afterMs)), execute: work)
        }
    )
}

extension RunInfo {
    /// This process's run: a fresh random id, the pid, now, and the bundle's
    /// version and build.
    static func current(bundle: Bundle = .main) -> RunInfo {
        var generator = SystemRandomNumberGenerator()
        var runId = ""
        for _ in 0..<16 {
            let byte = UInt8.random(in: .min ... .max, using: &generator)
            runId += String(byte >> 4, radix: 16) + String(byte & 0x0F, radix: 16)
        }
        let info = bundle.infoDictionary ?? [:]
        #if DEBUG
        let debugBuild = true
        #else
        let debugBuild = false
        #endif
        return RunInfo(
            runId: runId,
            pid: Int64(ProcessInfo.processInfo.processIdentifier),
            startedAtMs: epochMilliseconds(Date()) ?? 0,
            appVersion: (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            appBuild: (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            debugBuild: debugBuild
        )
    }
}

/// The binaries that ship in the app bundle, by file name: what makes an
/// image in-app. Names are stable across builds; UUIDs are not.
enum AppBundle {
    static func binaryNames(bundle: Bundle = .main, fileManager: FileManager = .default) -> Set<String> {
        let entries = bundle.privateFrameworksURL.flatMap { try? fileManager.contentsOfDirectory(atPath: $0.path) }
        return binaryNames(executable: bundle.executableURL?.lastPathComponent, frameworkEntries: entries ?? [])
    }

    /// The main executable's name plus every binary in `Frameworks/`:
    /// `X.framework` is `X`, `libY.dylib` stays `libY.dylib`.
    static func binaryNames(executable: String?, frameworkEntries: [String]) -> Set<String> {
        var names = Set<String>()
        if let executable, !executable.isEmpty {
            names.insert(executable)
        }
        for entry in frameworkEntries {
            if entry.hasSuffix(".framework") {
                let name = String(entry.dropLast(".framework".count))
                if !name.isEmpty { names.insert(name) }
            } else if entry.hasSuffix(".dylib") {
                names.insert(entry)
            }
        }
        return names
    }
}
