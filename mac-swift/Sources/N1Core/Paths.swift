import Foundation

public enum N1Paths {
    public static let bundleIdentifier = "com.phicomm.remotemic"
    public static let appVersion = "3.0.0"

    public static var s500Volume: URL {
        let env = ProcessInfo.processInfo.environment["N1_GUARD_VOLUME"]
        return URL(fileURLWithPath: env ?? "", isDirectory: true)
    }

    public static var s500UUID: String {
        ProcessInfo.processInfo.environment["N1_GUARD_VOLUME_UUID"] ?? ""
    }

    public static var projectRoot: URL {
        if let env = ProcessInfo.processInfo.environment["N1_PROJECT_ROOT"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    public static var runtimeRoot: URL {
        if let env = ProcessInfo.processInfo.environment["N1_RUNTIME_ROOT"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("PhicommRemoteMic", isDirectory: true)
    }

    public static var dataDir: URL {
        if let env = ProcessInfo.processInfo.environment["N1_DATA_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return runtimeRoot.appendingPathComponent("data", isDirectory: true)
    }

    public static var logsDir: URL {
        if let env = ProcessInfo.processInfo.environment["N1_LOG_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return runtimeRoot.appendingPathComponent("logs", isDirectory: true)
    }

    public static var recordingsDir: URL {
        dataDir.appendingPathComponent("recordings", isDirectory: true)
    }

    public static var backupsDir: URL {
        runtimeRoot.appendingPathComponent("backups", isDirectory: true)
    }

    public static var configPath: URL {
        dataDir.appendingPathComponent("config.json", isDirectory: false)
    }

    public static var profilesPath: URL {
        dataDir.appendingPathComponent("profiles.json", isDirectory: false)
    }

    public static var lockPath: URL {
        dataDir.appendingPathComponent("instance.lock", isDirectory: false)
    }

    public static var logPath: URL {
        logsDir.appendingPathComponent("n1-remote.log", isDirectory: false)
    }

    public static var appBundlePath: URL {
        runtimeRoot.appendingPathComponent("PhicommRemoteMic.app", isDirectory: true)
    }

    public static func resolveFFmpegPath() -> String {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["N1_FFMPEG"],
           !env.isEmpty,
           fm.isExecutableFile(atPath: env) {
            return env
        }
        for candidate in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return "ffmpeg"
    }

    /// Optional external volume guard when `N1_GUARD_VOLUME` and `N1_GUARD_VOLUME_UUID` are set.
    public static func verifyS500Volume() -> Bool {
        let expectedUUID = s500UUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let volPath = ProcessInfo.processInfo.environment["N1_GUARD_VOLUME"] ?? ""
        if expectedUUID.isEmpty || volPath.isEmpty {
            return true
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: volPath, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        proc.arguments = ["info", "-plist", volPath]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return false }
            guard let plist = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any] else {
                return false
            }
            return (plist["VolumeUUID"] as? String)?.uppercased() == expectedUUID.uppercased()
        } catch {
            return false
        }
    }

    public static func ensureRuntimeDirs() throws {
        let fm = FileManager.default
        for dir in [dataDir, logsDir, recordingsDir, backupsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
