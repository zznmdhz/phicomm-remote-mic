import Foundation

public final class LogBus: @unchecked Sendable {
    private let lock = NSLock()
    private let logPath: URL
    private let maxBytes: UInt64
    private let backupCount: Int
    private let ringCapacity: Int
    private let echoStdout: Bool

    private var ring: [LogEntry] = []
    private var nextId: UInt64 = 1
    private var subscribers: [UUID: (LogEntry) -> Void] = [:]
    private var fileHandle: FileHandle?
    private let formatter: DateFormatter

    public init(
        logPath: URL = N1Paths.logPath,
        maxBytes: UInt64 = 2 * 1024 * 1024,
        backupCount: Int = 3,
        ringCapacity: Int = 200,
        echoStdout: Bool = false
    ) {
        self.logPath = logPath
        self.maxBytes = maxBytes
        self.backupCount = max(1, backupCount)
        self.ringCapacity = max(20, ringCapacity)
        self.echoStdout = echoStdout
        self.ring.reserveCapacity(self.ringCapacity)

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        self.formatter = fmt

        try? FileManager.default.createDirectory(
            at: logPath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        openLogFileLocked()
    }

    deinit {
        close()
    }

    @discardableResult
    public func log(_ subsystem: String, _ message: String, level: String = "INFO") -> LogEntry {
        let now = Date()
        let sub = subsystem.isEmpty ? "app" : subsystem.lowercased()
        let lvl = level.isEmpty ? "INFO" : level.uppercased()
        let epochMs = Int64(now.timeIntervalSince1970 * 1000.0)

        var subs: [(LogEntry) -> Void] = []
        let entry: LogEntry

        lock.lock()
        let ts = formatter.string(from: now)
        let id = nextId
        nextId &+= 1
        entry = LogEntry(id: id, ts: ts, epochMs: epochMs, level: lvl, subsystem: sub, msg: message)
        ring.append(entry)
        if ring.count > ringCapacity {
            ring.removeFirst(ring.count - ringCapacity)
        }
        let line = "\(ts) [\(lvl)] [\(sub)] \(message)\n"
        writeLineLocked(line)
        if echoStdout {
            try? FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
        }
        subs = Array(subscribers.values)
        lock.unlock()

        for cb in subs {
            cb(entry)
        }
        return entry
    }

    @discardableResult
    public func info(_ subsystem: String, _ message: String) -> LogEntry {
        log(subsystem, message, level: "INFO")
    }

    @discardableResult
    public func warn(_ subsystem: String, _ message: String) -> LogEntry {
        log(subsystem, message, level: "WARN")
    }

    @discardableResult
    public func error(_ subsystem: String, _ message: String) -> LogEntry {
        log(subsystem, message, level: "ERROR")
    }

    @discardableResult
    public func debug(_ subsystem: String, _ message: String) -> LogEntry {
        log(subsystem, message, level: "DEBUG")
    }

    public func recent(limit: Int = 200, subsystem: String? = nil) -> [LogEntry] {
        let clamped = max(1, min(limit, ringCapacity))
        let filter = (subsystem ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        lock.lock()
        let snapshot = ring
        lock.unlock()

        let filtered: [LogEntry]
        if filter.isEmpty || filter == "all" {
            filtered = snapshot
        } else if filter == "error" {
            filtered = snapshot.filter {
                $0.level == "ERROR" || $0.level == "WARN" || $0.level == "WARNING" || $0.level == "CRITICAL"
            }
        } else {
            filtered = snapshot.filter { $0.subsystem == filter }
        }
        if filtered.count <= clamped {
            return filtered
        }
        return Array(filtered.suffix(clamped))
    }

    @discardableResult
    public func subscribe(_ callback: @escaping (LogEntry) -> Void) -> () -> Void {
        let token = UUID()
        lock.lock()
        subscribers[token] = callback
        lock.unlock()
        return { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.subscribers.removeValue(forKey: token)
            self.lock.unlock()
        }
    }

    public func clearMemory() {
        lock.lock()
        ring.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    public func close() {
        lock.lock()
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil
        lock.unlock()
    }

    private func openLogFileLocked() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logPath.path) {
            fm.createFile(atPath: logPath.path, contents: nil)
        }
        if let fh = try? FileHandle(forWritingTo: logPath) {
            _ = try? fh.seekToEnd()
            self.fileHandle = fh
        }
    }

    private func writeLineLocked(_ line: String) {
        if fileHandle == nil {
            openLogFileLocked()
        }
        guard let fh = fileHandle else { return }
        if let data = line.data(using: .utf8) {
            do {
                try fh.write(contentsOf: data)
                let offset = try fh.offset()
                if offset >= maxBytes {
                    rotateLocked()
                }
            } catch {
                try? fh.close()
                fileHandle = nil
            }
        }
    }

    private func rotateLocked() {
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil

        let fm = FileManager.default
        let base = logPath.path
        let oldest = "\(base).\(backupCount)"
        try? fm.removeItem(atPath: oldest)

        if backupCount > 1 {
            for idx in stride(from: backupCount - 1, through: 1, by: -1) {
                let src = "\(base).\(idx)"
                let dst = "\(base).\(idx + 1)"
                if fm.fileExists(atPath: src) {
                    try? fm.removeItem(atPath: dst)
                    try? fm.moveItem(atPath: src, toPath: dst)
                }
            }
        }
        if fm.fileExists(atPath: base) {
            let firstBackup = "\(base).1"
            try? fm.removeItem(atPath: firstBackup)
            try? fm.moveItem(atPath: base, toPath: firstBackup)
        }
        openLogFileLocked()
    }
}
