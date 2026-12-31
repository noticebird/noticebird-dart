import Foundation

/// The capture options `start` passes.
public struct CaptureOptions: Equatable, Sendable {
    public var strict: Bool
    public var hangs: Bool
    public var diskWrites: Bool

    public init(strict: Bool, hangs: Bool, diskWrites: Bool) {
        self.strict = strict
        self.hangs = hangs
        self.diskWrites = diskWrites
    }
}

/// This process's run, recorded in `runs/<runId>/run.json`.
struct RunInfo: Equatable {
    let runId: String
    let pid: Int64
    let startedAtMs: Int64
    let appVersion: String?
    let appBuild: String?
    let debugBuild: Bool

    /// The run of a `run.json`, or nil when it is no version-1 run.
    init?(json: JSONValue) {
        guard let object = json.objectValue, object["version"] == .integer(1),
              let runId = object["runId"]?.stringValue,
              let pid = object["pid"]?.integerValue,
              let startedAtMs = object["startedAtMs"]?.integerValue
        else { return nil }
        self.init(
            runId: runId,
            pid: pid,
            startedAtMs: startedAtMs,
            appVersion: object["appVersion"]?.stringValue,
            appBuild: object["appBuild"]?.stringValue,
            debugBuild: object["debugBuild"]?.boolValue ?? false
        )
    }

    init(runId: String, pid: Int64, startedAtMs: Int64, appVersion: String?, appBuild: String?, debugBuild: Bool) {
        self.runId = runId
        self.pid = pid
        self.startedAtMs = startedAtMs
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.debugBuild = debugBuild
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "version": .integer(1),
            "runId": .string(runId),
            "pid": .integer(pid),
            "startedAtMs": .integer(startedAtMs),
            "debugBuild": .bool(debugBuild),
        ]
        object["appVersion"] = appVersion.map(JSONValue.string)
        object["appBuild"] = appBuild.map(JSONValue.string)
        return .object(object)
    }
}

/// `runs/<runId>/hang.json`: a main thread that does not answer, as the
/// `hangWatch` record it becomes when nothing else reports it. Not
/// `reportable` when it may only be the `mainThreadHang` of a crash.
struct OpenHangFile: Equatable {
    let record: NativeCrashRecord
    let reportable: Bool

    init(record: NativeCrashRecord, reportable: Bool) {
        self.record = record
        self.reportable = reportable
    }

    /// Nil when [json] is not a version-1 file of the hang watch.
    init?(json: JSONValue) {
        guard let object = json.objectValue, object["version"] == .integer(1),
              let record = object["record"].flatMap(NativeCrashRecord.init(json:)),
              record.fields.source == .hangWatch,
              let reportable = object["reportable"]?.boolValue
        else { return nil }
        self.init(record: record, reportable: reportable)
    }

    var json: JSONValue {
        .object(["version": .integer(1), "reportable": .bool(reportable), "record": record.json])
    }
}

/// `state.json`.
struct StoreState: Equatable {
    var enabled = false
    var strict = true
    var hangs = false
    var diskWrites = false
    var unconfirmedRuns: Int64 = 0
    /// On iOS: when capture was first enabled. Diagnostics from before are
    /// not recorded — they predate the opt-in.
    var exitWatermarkMs: Int64?

    static let disabled = StoreState()

    /// Nil when [json] is not a version-1 state.
    init?(json: JSONValue) {
        guard let object = json.objectValue, object["version"] == .integer(1),
              let enabled = object["enabled"]?.boolValue
        else { return nil }
        self.enabled = enabled
        guard enabled else { return }
        // A missing option fails closed: strict unless it says otherwise.
        strict = object["strict"]?.boolValue ?? true
        hangs = object["hangs"]?.boolValue ?? false
        diskWrites = object["diskWrites"]?.boolValue ?? false
        unconfirmedRuns = max(0, object["unconfirmedRuns"]?.integerValue ?? 0)
        exitWatermarkMs = object["exitWatermarkMs"]?.integerValue
    }

    init() {}

    var json: JSONValue {
        guard enabled else { return .object(["version": .integer(1), "enabled": .bool(false)]) }
        var object: [String: JSONValue] = [
            "version": .integer(1),
            "enabled": .bool(true),
            "strict": .bool(strict),
            "hangs": .bool(hangs),
            "diskWrites": .bool(diskWrites),
            "unconfirmedRuns": .integer(unconfirmedRuns),
        ]
        object["exitWatermarkMs"] = exitWatermarkMs.map(JSONValue.integer)
        return .object(object)
    }

    func records(_ kind: DiagnosticKind) -> Bool {
        switch kind {
        case .crash: return true
        case .hang: return hangs
        case .diskWriteException: return diskWrites
        }
    }
}

/// The on-disk half of the collector (the native contract, "Storage"):
/// `Application Support/noticebird_native/v1/` with the state, the
/// seen-set, the inbox and the run records.
///
/// Not thread-safe by design: the collector calls it from one serial queue
/// only, which is what makes claims atomic across engines. One store serves
/// one process: besides the files it holds whether this run records at all
/// (a dormant run does not, see [registerProcess]). Foundation only,
/// so it is tested with `swift test` like the normalizer; the backup
/// exclusion exists where backups do (iOS, macOS). Every write is a
/// temporary file renamed over the target; every unreadable file is deleted.
/// It uses no required-reason API: no `UserDefaults`, no file timestamps
/// (the times live inside the files), no disk-space queries.
final class NativeCrashStore {
    static let maxInboxRecords = 20
    static let maxRecordAgeMs: Int64 = 30 * 24 * 60 * 60 * 1000
    static let maxSeenIds = 256
    static let maxRuns = 5
    static let claimLeaseMs: Int64 = 10 * 60 * 1000
    static let retryLeaseMs: Int64 = 24 * 60 * 60 * 1000
    static let maxUnconfirmedRuns: Int64 = 3
    /// MetricKit stamps a payload with the start of the period it covers,
    /// which may be coarser than the crash itself, so the opt-in filter
    /// allows a day of slack rather than drop a crash of the first minutes.
    static let optInSlackMs: Int64 = 24 * 60 * 60 * 1000
    /// How long MetricKit gets to report a watched hang before the watch's own
    /// record is delivered, from the start of the run after the hang's: it
    /// delivers shortly after a launch, or with its daily delivery.
    static let systemReportGraceMs: Int64 = 24 * 60 * 60 * 1000
    /// How far MetricKit's duration of a hang may be from the watch's.
    static let hangToleranceMs: Int64 = 1000
    static let maxWatchedHangs = 16
    /// Diagnostics normalized per delivery; the inbox keeps 20 anyway.
    static let maxReportsPerDelivery = 64
    /// No file of ours comes near this; anything larger is not ours.
    static let maxFileBytes = 256 * 1024

    /// `noticebird_native/`, excluded from backups.
    let rootDirectory: URL
    /// `noticebird_native/v1/`.
    let directory: URL
    private let fileManager: FileManager
    private var excludedFromBackup = false
    /// This run records nothing: set at registration after too many
    /// unconfirmed runs, cleared by `start`.
    private var dormant = false
    /// Whether this run watches its main thread: it records, with `hangs`.
    private(set) var watchesHangs = false

    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var seenURL: URL { directory.appendingPathComponent("seen.json") }
    private var inboxDirectory: URL { directory.appendingPathComponent("inbox", isDirectory: true) }
    private var runsDirectory: URL { directory.appendingPathComponent("runs", isDirectory: true) }

    init(rootDirectory: URL, fileManager: FileManager = .default) throws {
        self.rootDirectory = rootDirectory
        self.directory = rootDirectory.appendingPathComponent("v1", isDirectory: true)
        self.fileManager = fileManager
        try ensureDirectories()
    }

    /// The store in this app's Application Support directory.
    static func inApplicationSupport(fileManager: FileManager = .default) throws -> NativeCrashStore {
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return try NativeCrashStore(
            rootDirectory: support.appendingPathComponent("noticebird_native", isDirectory: true),
            fileManager: fileManager
        )
    }

    // MARK: - Lifecycle

    /// At the first plugin registration of a process, while enabled: count
    /// the run as unconfirmed until `start` confirms it, and record it.
    ///
    /// After three unconfirmed runs in a row (the host removed native
    /// capture, or the app dies before Dart starts) this run is dormant: it
    /// writes no run record and no diagnostic until a `start`. With an empty
    /// inbox everything is purged. A non-empty inbox is kept with the ledger,
    /// so a crash-on-launch loop's reports reach the platform once a fixed
    /// build starts again; its records still expire, and the first
    /// registration that finds it empty purges.
    func registerProcess(_ run: RunInfo, nowMs: Int64) throws {
        var state = loadState()
        dormant = state.enabled && state.unconfirmedRuns >= Self.maxUnconfirmedRuns
        guard state.enabled else { return }
        if dormant {
            if expire(loadInbox(), nowMs: nowMs).isEmpty { try purge() }
            return
        }
        state.unconfirmedRuns += 1
        try save(state)
        watchesHangs = state.hangs
        try recordRun(run)
        _ = settleHangs(state, current: run.runId, nowMs: nowMs)
        pruneRuns(keeping: run.runId)
    }

    /// `start`: enable capture with [options], confirm the run, and record it
    /// if registration did not — a dormant run records again from here.
    /// Switching `strict` on strips the messages already in the inbox first.
    /// Returns how many records of earlier runs' hangs became claimable.
    @discardableResult
    func start(_ options: CaptureOptions, run: RunInfo, nowMs: Int64) throws -> Int {
        var state = loadState()
        if options.strict, !(state.enabled && state.strict) {
            stripExceptionMessages()
        }
        state.enabled = true
        state.strict = options.strict
        state.hangs = options.hangs
        state.diskWrites = options.diskWrites
        state.unconfirmedRuns = 0
        if state.exitWatermarkMs == nil { state.exitWatermarkMs = nowMs }
        try save(state)
        dormant = false
        watchesHangs = state.hangs
        try recordRun(run)
        let settled = settleHangs(state, current: run.runId, nowMs: nowMs)
        pruneRuns(keeping: run.runId)
        return settled
    }

    /// No engine wants the hang watch any more; the options stay as they are,
    /// and the next `start` watches again.
    func stopWatching() { watchesHangs = false }

    /// `disable`: delete everything and stay disabled.
    func disable() throws {
        watchesHangs = false
        try purge()
    }

    func loadState() -> StoreState {
        guard let json = readJSON(stateURL), let state = StoreState(json: json) else {
            removeItem(stateURL)
            return .disabled
        }
        return state
    }

    private func save(_ state: StoreState) throws {
        try ensureDirectories()
        try write(state.json, to: stateURL)
    }

    private func purge() throws {
        if fileManager.fileExists(atPath: directory.path) {
            try fileManager.removeItem(at: directory)
        }
        try save(.disabled)
    }

    // MARK: - Runs

    /// Writes this run's `run.json` once.
    private func recordRun(_ run: RunInfo) throws {
        let runFile = runURL(run.runId, "run.json")
        guard !fileManager.fileExists(atPath: runFile.path) else { return }
        try fileManager.createDirectory(at: runFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(run.json, to: runFile)
    }

    private func runURL(_ runId: String, _ file: String) -> URL {
        runsDirectory.appendingPathComponent(runId, isDirectory: true).appendingPathComponent(file)
    }

    /// The runs of the ledger, the oldest first.
    private func loadRuns() -> [RunInfo] {
        ((try? fileManager.contentsOfDirectory(atPath: runsDirectory.path)) ?? [])
            .compactMap { readJSON(runURL($0, "run.json")).flatMap(RunInfo.init(json:)) }
            .sorted { ($0.startedAtMs, $0.runId) < ($1.startedAtMs, $1.runId) }
    }

    /// Writes the run's sign of life; throws when the run has no directory.
    func writeAlive(_ runId: String, aliveAtMs: Int64) throws {
        try write(.object(["version": .integer(1), "aliveAtMs": .integer(aliveAtMs)]), to: runURL(runId, "alive.json"))
    }

    /// Writes the run's open hang; throws when the run has no directory.
    func writeHang(_ runId: String, _ hang: OpenHangFile) throws {
        try write(hang.json, to: runURL(runId, "hang.json"))
    }

    /// The run's open hang, or nil when there is none; one that does not read
    /// is deleted.
    func loadHang(_ runId: String) -> OpenHangFile? {
        guard let json = readJSON(runURL(runId, "hang.json")) else { return nil }
        guard let hang = OpenHangFile(json: json), hang.record.fields.runId == runId else {
            deleteHang(runId)
            return nil
        }
        return hang
    }

    func deleteHang(_ runId: String) {
        removeItem(runURL(runId, "hang.json"))
    }

    /// Keeps the run directories with the newest `startedAtMs` (a directory
    /// without a readable `run.json` counts as oldest) — and always the
    /// current one, whatever the clock says.
    private func pruneRuns(keeping currentRunId: String) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: runsDirectory.path) else { return }
        var others: [(name: String, startedAtMs: Int64)] = []
        for name in names where name != currentRunId {
            let url = runsDirectory.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                removeItem(url)
                continue
            }
            let run = readJSON(url.appendingPathComponent("run.json"))?.objectValue
            others.append((name, run?["startedAtMs"]?.integerValue ?? .min))
        }
        others.sort { ($0.startedAtMs, $0.name) > ($1.startedAtMs, $1.name) }
        for stale in others.dropFirst(Self.maxRuns - 1) {
            removeItem(runsDirectory.appendingPathComponent(stale.name))
        }
    }

    // MARK: - Inbox

    private struct InboxEntry {
        var record: NativeCrashRecord
        var claimedUntilMs: Int64?
        /// A watched hang that waits for MetricKit's report of it, and is not
        /// claimable until then.
        var awaitsSystemReport = false
        /// The id of the watched hang this is MetricKit's report of: writing
        /// this record is what takes that one's place, so an app killed right
        /// after it, or an inbox that cannot take it, tells the hang once.
        var replaces: String?
    }

    /// Normalizes and records what a delivery holds, under the current
    /// state; returns how many claimable records the inbox got. A dormant run
    /// drops it unread. A hang shorter than the hang watch's threshold is no
    /// hang here either.
    func ingest(
        _ reports: [NativeDiagnosticReport],
        current runId: String,
        inAppBinaryNames: Set<String>,
        nowMs: Int64
    ) -> Int {
        guard !dormant else { return 0 }
        let state = loadState()
        guard state.enabled else { return 0 }
        let wanted = reports.filter { state.records($0.kind) }
            .sorted { $0.occurredAtMs > $1.occurredAtMs }
            .prefix(Self.maxReportsPerDelivery)
        let normalized = wanted.compactMap { report in
            NativeCrashNormalizer.normalize(
                report.json,
                context: NormalizationContext(
                    kind: report.kind,
                    occurredAtMs: report.occurredAtMs,
                    inAppBinaryNames: inAppBinaryNames,
                    strict: state.strict,
                    hangDurationMs: report.hangDurationMs,
                    bytesWritten: report.bytesWritten
                )
            )
        }
        let records = normalized.filter { record in
            isRecorded(record, state: state, nowMs: nowMs)
                && (record.kind != .hang || (record.fields.durationMs ?? HangWatch.thresholdMs) >= HangWatch.thresholdMs)
        }
        let added = add(matchWatchedHangs(records, current: runId), state: state, nowMs: nowMs)
        return added.claimable + settleHangs(state, current: runId, nowMs: nowMs)
    }

    /// Adds the hang the app of this run lived through, which waits for
    /// MetricKit's report of it. False when it could not be written.
    func addWatchedHang(_ record: NativeCrashRecord, nowMs: Int64) -> Bool {
        add([InboxEntry(record: record, awaitsSystemReport: true)], state: loadState(), nowMs: nowMs).unwritten == 0
    }

    /// Adds what the inbox does not hold, was not settled and is to be
    /// recorded; answers how many of them are in it, and how many could not be
    /// written.
    private func add(_ entries: [InboxEntry], state: StoreState, nowMs: Int64) -> (claimable: Int, unwritten: Int) {
        var known = Set(expire(loadInbox(), nowMs: nowMs).map(\.record.recordId)).union(loadSeen().ids)
        var added = Set<String>()
        var unwritten = 0
        for entry in entries {
            let recordId = entry.record.recordId
            guard !known.contains(recordId), isRecorded(entry.record, state: state, nowMs: nowMs) else { continue }
            do {
                try writeEntry(entry)
            } catch {
                unwritten += 1
                continue
            }
            known.insert(recordId)
            added.insert(recordId)
        }
        // Over the cap, the hangs and disk writes go first, then the crashes,
        // each the oldest first — new ones included.
        let ordered = loadInbox().sorted { a, b in
            a.record.kind.isFatal == b.record.kind.isFatal ? Self.oldestFirst(a, b) : !a.record.kind.isFatal
        }
        for entry in ordered.prefix(max(0, ordered.count - Self.maxInboxRecords)) {
            removeItem(inboxURL(entry.record.recordId))
            added.remove(entry.record.recordId)
        }
        return (added.count, unwritten)
    }

    /// Whether [record] is recent enough, not from before the opt-in, and holds
    /// no message under `strict`.
    private func isRecorded(_ record: NativeCrashRecord, state: StoreState, nowMs: Int64) -> Bool {
        record.occurredAtMs >= Self.subtract(nowMs, Self.maxRecordAgeMs)
            && record.occurredAtMs >= Self.subtract(state.exitWatermarkMs ?? .min, Self.optInSlackMs)
            && (!state.strict || record.fields.exceptionMessage == nil)
    }

    /// `claim`: the unclaimed records, the crashes before the hangs and disk
    /// writes and each the oldest first, leased for 10 minutes.
    func claim(max: Int, nowMs: Int64) -> [NativeCrashRecord] {
        guard max > 0, loadState().enabled else { return [] }
        let claimable = expire(loadInbox(), nowMs: nowMs)
            .filter { !$0.awaitsSystemReport && ($0.claimedUntilMs ?? .min) <= nowMs }
            .sorted { a, b in
                a.record.kind.isFatal == b.record.kind.isFatal ? Self.oldestFirst(a, b) : a.record.kind.isFatal
            }
            .prefix(Swift.min(max, Self.maxInboxRecords))
        var claimed: [NativeCrashRecord] = []
        for var entry in claimable {
            entry.claimedUntilMs = Self.add(nowMs, Self.claimLeaseMs)
            do {
                try writeEntry(entry)
                claimed.append(entry.record)
            } catch {
                // Not leased, so not handed out: it stays claimable.
            }
        }
        return claimed
    }

    /// `settle`: a delivered record is deleted and remembered as seen; an
    /// undelivered one is leased for 24 hours. An unknown id does nothing.
    func settle(recordId: String, delivered: Bool, nowMs: Int64) throws {
        guard NativeCrashRecord.isRecordId(recordId), var entry = loadEntry(inboxURL(recordId)),
              entry.record.recordId == recordId
        else { return }
        if delivered {
            // Its record was what told the hang apart from an untold one.
            if let replaced = entry.replaces, let runId = entry.record.fields.runId { try markTold(replaced, of: runId) }
            removeItem(inboxURL(recordId))
            var seen = loadSeen()
            seen.add(recordId)
            if let hang = WatchedHang(entry.record) { seen.watchedHangs.append(hang) }
            try save(seen)
        } else {
            entry.claimedUntilMs = Self.add(nowMs, Self.retryLeaseMs)
            try writeEntry(entry)
        }
    }

    /// Every readable entry; what does not read, and a watched hang another
    /// entry took the place of, is deleted.
    private func loadInbox() -> [InboxEntry] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: inboxDirectory.path) else { return [] }
        var entries: [InboxEntry] = []
        for name in names {
            let url = inboxDirectory.appendingPathComponent(name)
            // Anything but `<recordId>.json` — a leftover temporary file
            // included — is not a record.
            let recordId = name.hasSuffix(".json") ? String(name.dropLast(5)) : ""
            guard NativeCrashRecord.isRecordId(recordId) else {
                removeItem(url)
                continue
            }
            guard let entry = loadEntry(url), entry.record.recordId == recordId else {
                removeItem(url)
                continue
            }
            entries.append(entry)
        }
        let replaced = Set(entries.compactMap(\.replaces))
        return entries.filter { entry in
            guard replaced.contains(entry.record.recordId) else { return true }
            removeItem(inboxURL(entry.record.recordId))
            return false
        }
    }

    private func loadEntry(_ url: URL) -> InboxEntry? {
        guard var object = readJSON(url)?.objectValue else { return nil }
        var claimedUntilMs: Int64?
        if let claim = object.removeValue(forKey: "claimedUntilMs") {
            guard let value = claim.integerValue else { return nil }
            claimedUntilMs = value
        }
        var awaitsSystemReport = false
        if let awaits = object.removeValue(forKey: "awaitsSystemReport") {
            guard let value = awaits.boolValue else { return nil }
            awaitsSystemReport = value
        }
        var replaces: String?
        if let replaced = object.removeValue(forKey: "replaces") {
            guard let value = replaced.stringValue, NativeCrashRecord.isRecordId(value) else { return nil }
            replaces = value
        }
        guard let record = NativeCrashRecord(json: .object(object)) else { return nil }
        return InboxEntry(
            record: record,
            claimedUntilMs: claimedUntilMs,
            awaitsSystemReport: awaitsSystemReport,
            replaces: replaces
        )
    }

    private func writeEntry(_ entry: InboxEntry) throws {
        guard var object = entry.record.json.objectValue else { return }
        object["claimedUntilMs"] = entry.claimedUntilMs.map(JSONValue.integer)
        if entry.awaitsSystemReport { object["awaitsSystemReport"] = .bool(true) }
        object["replaces"] = entry.replaces.map(JSONValue.string)
        try ensureDirectories()
        try write(.object(object), to: inboxURL(entry.record.recordId))
    }

    /// Removes `exceptionMessage` from every inbox record, keeping each
    /// record's id and claim. A record that cannot be rewritten is deleted
    /// rather than keep its message.
    private func stripExceptionMessages() {
        for entry in loadInbox() where entry.record.fields.exceptionMessage != nil {
            let stripped = InboxEntry(record: entry.record.withoutExceptionMessage(), claimedUntilMs: entry.claimedUntilMs)
            do {
                try writeEntry(stripped)
            } catch {
                removeItem(inboxURL(entry.record.recordId))
            }
        }
    }

    /// Deletes records older than 30 days and returns the rest.
    private func expire(_ entries: [InboxEntry], nowMs: Int64) -> [InboxEntry] {
        let oldest = Self.subtract(nowMs, Self.maxRecordAgeMs)
        return entries.filter { entry in
            guard entry.record.occurredAtMs < oldest else { return true }
            removeItem(inboxURL(entry.record.recordId))
            return false
        }
    }

    private func inboxURL(_ recordId: String) -> URL {
        inboxDirectory.appendingPathComponent(recordId + ".json")
    }

    private static func oldestFirst(_ a: InboxEntry, _ b: InboxEntry) -> Bool {
        (a.record.occurredAtMs, a.record.recordId) < (b.record.occurredAtMs, b.record.recordId)
    }

    // MARK: - Whose report a hang is

    /// Decides whose the open hang of each earlier run is — the fatal report of
    /// that run in the inbox, or its own once MetricKit's grace is over — and
    /// lets go of the watched hangs whose grace is over. Returns how many
    /// records became claimable.
    private func settleHangs(_ state: StoreState, current currentRunId: String, nowMs: Int64) -> Int {
        let runs = loadRuns()
        let hung = runs.filter { $0.runId != currentRunId }.compactMap { run in loadHang(run.runId).map { (run, $0) } }
        var claimable = 0
        for (run, open) in hung {
            let entries = loadInbox()
            var hang = open
            if entries.contains(where: { $0.replaces == hang.record.recordId }) {
                hang = OpenHangFile(record: hang.record, reportable: false)
                try? markTold(hang.record.recordId, of: run.runId)
            }
            // Recorded, or given to its crash, before the app was killed with
            // the file still there.
            let settled = loadSeen().ids.contains(hang.record.recordId) || entries.contains { entry in
                entry.record.recordId == hang.record.recordId
                    || (entry.record.fields.runId == run.runId
                        && entry.record.fields.mainThreadHang?.startedAtMs == hang.record.occurredAtMs)
            }
            if !settled {
                let crash = entries.sorted(by: Self.oldestFirst).first { entry in
                    entry.record.kind.isFatal && entry.claimedUntilMs == nil && entry.record.fields.mainThreadHang == nil
                        && hungRun(of: entry.record, among: hung.map(\.0), of: runs, current: currentRunId) == run.runId
                }
                if var crash {
                    crash.record = crash.record.matched(
                        toRun: run.runId,
                        mainThreadHang: .init(
                            startedAtMs: hang.record.occurredAtMs,
                            durationMs: hang.record.fields.durationMs ?? 0
                        )
                    )
                    guard (try? writeEntry(crash)) != nil else { continue }
                } else {
                    guard isGraceOver(run.runId, runs: runs, nowMs: nowMs) else { continue }
                    if hang.reportable, state.hangs {
                        let added = add([InboxEntry(record: hang.record)], state: state, nowMs: nowMs)
                        guard added.unwritten == 0 else { continue }
                        claimable += added.claimable
                    }
                }
            }
            deleteHang(run.runId)
        }
        for var entry in loadInbox() where entry.awaitsSystemReport {
            guard isGraceOver(entry.record.fields.runId, runs: runs, nowMs: nowMs) else { continue }
            entry.awaitsSystemReport = false
            if (try? writeEntry(entry)) != nil { claimable += 1 }
        }
        return claimable
    }

    /// MetricKit told the open hang [recordId] of [runId]: it is no report of its
    /// own any more, but may still be a crash's.
    private func markTold(_ recordId: String, of runId: String) throws {
        guard let hang = loadHang(runId), hang.reportable, hang.record.recordId == recordId else { return }
        try writeHang(runId, OpenHangFile(record: hang.record, reportable: false))
    }

    /// The one of the [hung] runs that [crash] is the end of: the run with its
    /// process and, when iOS names no process, the only earlier run it can be
    /// of.
    private func hungRun(
        of crash: NativeCrashRecord,
        among hung: [RunInfo],
        of runs: [RunInfo],
        current currentRunId: String
    ) -> String? {
        if let runId = crash.fields.runId { return runId }
        if let pid = crash.fields.pid {
            return hung.last { $0.pid == pid && Self.isSameBuild(crash, $0) }?.runId
        }
        let candidates = runs.indices.filter { index in
            let next = index + 1 < runs.count ? runs[index + 1].startedAtMs : .max
            return runs[index].runId != currentRunId && Self.isSameBuild(crash, runs[index]) && next > crash.occurredAtMs
        }
        return candidates.count == 1 ? runs[candidates[0]].runId : nil
    }

    private static func isSameBuild(_ record: NativeCrashRecord, _ run: RunInfo) -> Bool {
        (record.fields.appVersion == nil || run.appVersion == nil || record.fields.appVersion == run.appVersion)
            && (record.fields.appBuild == nil || run.appBuild == nil || record.fields.appBuild == run.appBuild)
    }

    /// Whether MetricKit had its time to report the hang of [runId]. Earlier
    /// when the next run would push it out of the ledger with its route and
    /// trail, and always for a run that is no longer in it.
    private func isGraceOver(_ runId: String?, runs: [RunInfo], nowMs: Int64) -> Bool {
        guard let index = runs.firstIndex(where: { $0.runId == runId }) else { return true }
        if runs.count - index >= Self.maxRuns { return true }
        guard index + 1 < runs.count else { return false }
        return Self.subtract(nowMs, runs[index + 1].startedAtMs) >= Self.systemReportGraceMs
    }

    /// [records] as entries, each MetricKit hang matched to the watched hang it
    /// is the report of. It takes the place of one nobody claimed yet, and of
    /// the report the hang a run ended in would become; of one already handed
    /// out it is the late report, which is left out.
    private func matchWatchedHangs(_ records: [NativeCrashRecord], current currentRunId: String) -> [InboxEntry] {
        var known = Set(loadInbox().map(\.record.recordId)).union(loadSeen().ids)
        var replaced = Set<String>()
        return records.compactMap { record in
            guard record.kind == .hang, known.insert(record.recordId).inserted else { return InboxEntry(record: record) }
            var seen = loadSeen()
            let recorded = loadInbox().filter { WatchedHang($0.record) != nil && !replaced.contains($0.record.recordId) }
            let open = loadRuns().filter { $0.runId != currentRunId }.compactMap { loadHang($0.runId) }
            let hangs = recorded.map { WatchedHang($0.record) } + open.map { WatchedHang($0.record) }
                + seen.watchedHangs.map(Optional.some)
            guard let match = Self.nearest(to: record, among: hangs) else { return InboxEntry(record: record) }

            let untold: NativeCrashRecord?
            if match < recorded.count {
                untold = recorded[match].claimedUntilMs == nil ? recorded[match].record : nil
            } else {
                untold = match < recorded.count + open.count ? open[match - recorded.count].record : nil
            }
            if let watched = untold {
                replaced.insert(watched.recordId)
                let matched = watched.fields.runId.map { record.matched(toRun: $0) } ?? record
                return InboxEntry(record: matched, replaces: watched.recordId)
            }
            if match >= recorded.count + open.count {
                seen.watchedHangs.remove(at: match - recorded.count - open.count)
            }
            seen.add(record.recordId)
            try? save(seen)
            return nil
        }
    }

    /// The index of the one of [hangs] that [record] reports: of the same
    /// process, with the nearest duration within the tolerance. Without a
    /// process it must be the only one that near.
    private static func nearest(to record: NativeCrashRecord, among hangs: [WatchedHang?]) -> Int? {
        guard let durationMs = record.fields.durationMs else { return nil }
        let near = hangs.indices.compactMap { index -> (index: Int, distanceMs: Int64)? in
            guard let hang = hangs[index], record.fields.pid == nil || record.fields.pid == hang.pid else { return nil }
            let distanceMs = abs(hang.durationMs - durationMs)
            return distanceMs <= hangToleranceMs ? (index, distanceMs) : nil
        }
        if record.fields.pid == nil, near.count > 1 { return nil }
        return near.min { $0.distanceMs < $1.distanceMs }?.index
    }

    // MARK: - Seen

    /// A hang of the hang watch, as MetricKit's report of it is recognized.
    private struct WatchedHang {
        let pid: Int64
        let durationMs: Int64

        /// Nil for any record but the hang watch's.
        init?(_ record: NativeCrashRecord) {
            guard record.fields.source == .hangWatch, let pid = record.fields.pid,
                  let durationMs = record.fields.durationMs
            else { return nil }
            self.pid = pid
            self.durationMs = durationMs
        }

        init?(json: JSONValue) {
            guard let object = json.objectValue, let pid = object["pid"]?.integerValue,
                  let durationMs = object["durationMs"]?.integerValue,
                  (0...NativeCrashRecord.maxHangDurationMs).contains(durationMs)
            else { return nil }
            self.pid = pid
            self.durationMs = durationMs
        }

        var json: JSONValue { .object(["pid": .integer(pid), "durationMs": .integer(durationMs)]) }
    }

    /// `seen.json`: the settled ids and the settled hangs of the hang watch,
    /// newest last. Only what iOS keeps: Android's `jvmCrashes` never applies
    /// here.
    private struct Seen {
        var ids: [String] = []
        var watchedHangs: [WatchedHang] = []

        mutating func add(_ recordId: String) {
            ids.removeAll { $0 == recordId }
            ids.append(recordId)
        }
    }

    private func save(_ seen: Seen) throws {
        var object: [String: JSONValue] = [
            "version": .integer(1),
            "ids": .array(seen.ids.suffix(Self.maxSeenIds).map(JSONValue.string)),
        ]
        if !seen.watchedHangs.isEmpty {
            object["watchedHangs"] = .array(seen.watchedHangs.suffix(Self.maxWatchedHangs).map(\.json))
        }
        try write(.object(object), to: seenURL)
    }

    /// Reads `seen.json`. Other keys are ignored, Android's optional
    /// `jvmCrashes` among them: it does not make the file unreadable.
    private func loadSeen() -> Seen {
        guard let json = readJSON(seenURL) else { return Seen() }
        guard let object = json.objectValue, object["version"] == .integer(1),
              let ids = object["ids"]?.arrayValue
        else {
            removeItem(seenURL)
            return Seen()
        }
        return Seen(
            ids: Array(ids.compactMap(\.stringValue).filter(NativeCrashRecord.isRecordId).suffix(Self.maxSeenIds)),
            watchedHangs: (object["watchedHangs"]?.arrayValue ?? []).compactMap(WatchedHang.init(json:))
        )
    }

    // MARK: - Files

    private func ensureDirectories() throws {
        if !fileManager.fileExists(atPath: rootDirectory.path) {
            try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            excludedFromBackup = false
        }
        if !excludedFromBackup {
            #if os(iOS) || os(macOS)
            var root = rootDirectory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            #endif
            excludedFromBackup = true
        }
        try fileManager.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: runsDirectory, withIntermediateDirectories: true)
    }

    /// Writes `<name>.tmp` beside [url], then renames it over [url].
    private func write(_ value: JSONValue, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".tmp")
        try value.canonicalData.write(to: temporary)
        guard rename(temporary.path, url.path) == 0 else {
            removeItem(temporary)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// The JSON in [url]; nil when there is none. A file that cannot be read
    /// or parsed is deleted.
    private func readJSON(_ url: URL) -> JSONValue? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        guard let data = readCapped(url), let json = JSONValue(parsing: data) else {
            removeItem(url)
            return nil
        }
        return json
    }

    private func readCapped(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maxFileBytes + 1), data.count <= Self.maxFileBytes else {
            return nil
        }
        return data
    }

    private func removeItem(_ url: URL) {
        try? fileManager.removeItem(at: url)
    }

    private static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    private static func subtract(_ a: Int64, _ b: Int64) -> Int64 {
        let (difference, overflow) = a.subtractingReportingOverflow(b)
        return overflow ? .min : difference
    }
}
