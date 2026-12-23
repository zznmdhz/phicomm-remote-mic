import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

/// Fixed-capacity 4-byte-aligned PCM ring buffer safe for real-time CoreAudio render callbacks.
/// Zero heap allocations in `readIntoRT` and uses non-blocking `os_unfair_lock_trylock` in RT thread.
public final class AudioRingBuffer: @unchecked Sendable {
    public static let frameBytes = 4 // stereo int16
    public let capacity: Int

    private let storage: UnsafeMutablePointer<UInt8>
    private var readPos: Int = 0
    private var writePos: Int = 0
    private var size: Int = 0
    private var _overflows: Int = 0
    private var _underflows: Int = 0
    private var lock = os_unfair_lock_s()

    public init(capacity: Int = 65_536) {
        let aligned = max(4096, capacity - (capacity % Self.frameBytes))
        self.capacity = aligned
        self.storage = UnsafeMutablePointer<UInt8>.allocate(capacity: aligned)
        self.storage.initialize(repeating: 0, count: aligned)
    }

    deinit {
        storage.deallocate()
    }

    public var bufferedBytes: Int {
        os_unfair_lock_lock(&lock)
        let s = size
        os_unfair_lock_unlock(&lock)
        return s
    }

    public var overflows: Int {
        os_unfair_lock_lock(&lock)
        let o = _overflows
        os_unfair_lock_unlock(&lock)
        return o
    }

    public var underflows: Int {
        os_unfair_lock_lock(&lock)
        let u = _underflows
        os_unfair_lock_unlock(&lock)
        return u
    }

    /// Append PCM bytes; drops oldest frame-aligned bytes on overflow. Returns dropped byte count.
    @discardableResult
    public func write(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { rawBuf -> Int in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return 0
            }
            return writeBytes(base, count: rawBuf.count)
        }
    }

    @discardableResult
    public func writeBytes(_ src: UnsafePointer<UInt8>, count originalCount: Int) -> Int {
        guard originalCount > 0 else { return 0 }
        var ptr = src
        var n = originalCount
        var dropped = 0

        os_unfair_lock_lock(&lock)
        if n >= capacity {
            var excess = n - capacity
            let remMod = excess % Self.frameBytes
            if remMod != 0 {
                excess += (Self.frameBytes - remMod)
            }
            ptr = ptr.advanced(by: excess)
            n -= excess
            dropped = size + excess
            if dropped > 0 {
                _overflows += 1
            }
            readPos = 0
            writePos = 0
            size = 0
        } else if size + n > capacity {
            var need = (size + n) - capacity
            let remMod = need % Self.frameBytes
            if remMod != 0 {
                need += (Self.frameBytes - remMod)
            }
            need = min(need, size)
            readPos = (readPos + need) % capacity
            size -= need
            dropped = need
            if dropped > 0 {
                _overflows += 1
            }
        }

        let first = min(n, capacity - writePos)
        memcpy(storage.advanced(by: writePos), ptr, first)
        let rem = n - first
        if rem > 0 {
            memcpy(storage, ptr.advanced(by: first), rem)
        }
        writePos = (writePos + n) % capacity
        size += n
        os_unfair_lock_unlock(&lock)
        return dropped
    }

    /// Real-time safe read: zero allocations, never blocks on lock contention (fills silence if contended).
    @discardableResult
    public func readIntoRT(_ dst: UnsafeMutablePointer<UInt8>, byteCount want: Int) -> Int {
        guard want > 0 else { return 0 }
        guard os_unfair_lock_trylock(&lock) else {
            memset(dst, 0, want)
            return 0
        }
        let copied = min(want, size)
        if copied > 0 {
            let first = min(copied, capacity - readPos)
            memcpy(dst, storage.advanced(by: readPos), first)
            let rem = copied - first
            if rem > 0 {
                memcpy(dst.advanced(by: first), storage, rem)
            }
            readPos = (readPos + copied) % capacity
            size -= copied
        }
        let missing = want - copied
        if copied > 0 && missing > 0 {
            _underflows += 1
        }
        os_unfair_lock_unlock(&lock)

        if missing > 0 {
            memset(dst.advanced(by: copied), 0, missing)
        }
        return copied
    }

    /// Blocking read helper for unit tests.
    public func read(maxBytes want: Int) -> Data {
        guard want > 0 else { return Data() }
        var out = Data(count: want)
        let copied = out.withUnsafeMutableBytes { rawBuf -> Int in
            guard let dst = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            os_unfair_lock_lock(&lock)
            let c = min(want, size)
            if c > 0 {
                let first = min(c, capacity - readPos)
                memcpy(dst, storage.advanced(by: readPos), first)
                let rem = c - first
                if rem > 0 {
                    memcpy(dst.advanced(by: first), storage, rem)
                }
                readPos = (readPos + c) % capacity
                size -= c
            }
            os_unfair_lock_unlock(&lock)
            return c
        }
        if copied < want {
            out.count = copied
        }
        return out
    }

    public func clear() {
        os_unfair_lock_lock(&lock)
        readPos = 0
        writePos = 0
        size = 0
        os_unfair_lock_unlock(&lock)
    }
}

public struct BlackHoleDeviceInfo: Equatable, Sendable {
    public let deviceID: AudioDeviceID
    public let name: String
    public let outputChannels: Int
}

/// CoreAudio HAL lookup for BlackHole 2ch with >= 2 output channels.
public enum CoreAudioDeviceLookup {
    private static let cacheLock = NSLock()
    private static var cachedAt: TimeInterval = 0
    private static var cachedDevice: BlackHoleDeviceInfo?

    public static func findBlackHole(refresh: Bool = false) -> BlackHoleDeviceInfo? {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        if !refresh && cachedAt > 0 && (now - cachedAt) < 10.0 {
            let hit = cachedDevice
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let found = queryBlackHoleLive()
        cacheLock.lock()
        cachedAt = now
        cachedDevice = found
        cacheLock.unlock()
        return found
    }

    private static func queryBlackHoleLive() -> BlackHoleDeviceInfo? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return nil
        }

        for devID in deviceIDs {
            guard let name = deviceName(for: devID), name.contains("BlackHole 2ch") else {
                continue
            }
            let channels = outputChannelCount(for: devID)
            if channels >= 2 {
                return BlackHoleDeviceInfo(deviceID: devID, name: name, outputChannels: channels)
            }
        }
        return nil
    }

    private static func deviceName(for deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nameRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &nameRef)
        guard status == noErr, let cfStr = nameRef?.takeRetainedValue() else {
            return nil
        }
        return cfStr as String
    }

    private static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, rawPtr) == noErr else {
            return 0
        }
        let ablPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// CoreAudio HALOutput render callback (real-time audio thread: zero Swift allocations).
private let halRenderCallback: AURenderCallback = { (
    inRefCon,
    _,
    _,
    _,
    _,
    ioData
) -> OSStatus in
    guard let ioData else { return noErr }
    let ring = Unmanaged<AudioRingBuffer>.fromOpaque(inRefCon).takeUnretainedValue()
    let abl = UnsafeMutableAudioBufferListPointer(ioData)
    for idx in 0..<abl.count {
        if let mData = abl[idx].mData {
            let dst = mData.assumingMemoryBound(to: UInt8.self)
            ring.readIntoRT(dst, byteCount: Int(abl[idx].mDataByteSize))
        }
    }
    return noErr
}

public final class AudioEngine: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
    public static let sampleRate: Double = 48_000.0
    public static let channels: Int = 2
    public static let sampleWidth: Int = 2
    public static let frameBytes: Int = 4
    public static let defaultVadRms: Int = 300

    private let log: LogBus?
    public let recordingsDir: URL
    public let ffmpegPath: String
    public let ring: AudioRingBuffer

    private let stateLock = NSLock()
    private let queueLock = NSLock()
    private let queueSemaphore = DispatchSemaphore(value: 0)
    private var writeQueue: [Data] = []
    private let maxQueueDepth = 64

    private var running = false
    private var stopping = false
    private var runGen: UInt64 = 0
    private var ffmpegProcess: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var audioUnit: AudioUnit?
    private var blackholeReady = false
    private var ffmpegRunning = false
    private var supervisorTimer: DispatchSourceTimer?
    private var supervisorQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.audio.sup")
    private var writerQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.audio.writer")
    private var readerQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.audio.reader")
    private var stderrQueue = DispatchQueue(label: "com.mini.phicomm.remotemic.audio.stderr")
    private var restartBackoff: TimeInterval = 0.5
    private var nextRestartAt: TimeInterval = 0
    private var healthySince: TimeInterval = 0

    // Fragment reassembly (invoked on serial BLE_QUEUE)
    private var fragBuf = [UInt8](repeating: 0, count: 120)
    private var fragNext: UInt8 = 1

    // Telemetry
    private var _frames: Int = 0
    private var _droppedFragments: Int = 0
    private var _queueDrops: Int = 0
    private var _lastPacketTs: TimeInterval = 0
    private var _lastVoiceTs: TimeInterval = 0
    private var _rms: Double = 0
    private var _peakDb: Double = -60.0
    private var _peakTs: TimeInterval = 0
    private var _vadActive: Bool = false
    private var _utteranceStart: TimeInterval = 0
    private var _utteranceSec: Double = 0
    private var _vadRmsThreshold: Int
    private var _lastError: String?

    // Recording & playback
    private let recLock = NSLock()
    private var recActive = false
    private var recDeadline: TimeInterval = 0
    private var recChunks: [Data] = []
    private var player: AVAudioPlayer?
    private var playingName: String?

    public var onPacket: ((TimeInterval, Int, Bool) -> Void)?
    public var onRecordingFinished: ((RecordingItem) -> Void)?
    public var onPlaybackChanged: ((String?) -> Void)?

    public init(
        logBus: LogBus? = nil,
        recordingsDir: URL = N1Paths.recordingsDir,
        ffmpegPath: String = N1Paths.resolveFFmpegPath(),
        vadRmsThreshold: Int = defaultVadRms
    ) {
        self.log = logBus
        self.recordingsDir = recordingsDir
        self.ffmpegPath = ffmpegPath
        self.ring = AudioRingBuffer(capacity: 65_536)
        self._vadRmsThreshold = max(20, vadRmsThreshold)
        super.init()
    }

    deinit {
        stopPlayback()
        stop()
    }

    public var vadRmsThreshold: Int {
        get {
            stateLock.lock()
            let v = _vadRmsThreshold
            stateLock.unlock()
            return v
        }
        set {
            stateLock.lock()
            _vadRmsThreshold = max(20, min(5000, newValue))
            stateLock.unlock()
        }
    }

    public var lastPacketTime: TimeInterval {
        stateLock.lock()
        let v = _lastPacketTs
        stateLock.unlock()
        return v
    }

    public var isVadActive: Bool {
        stateLock.lock()
        let v = _vadActive
        stateLock.unlock()
        return v
    }

    public static func buildFFmpegArguments() -> [String] {
        [
            "-threads", "1",
            "-hide_banner",
            "-loglevel", "error",
            "-probesize", "32",
            "-analyzeduration", "0",
            "-fflags", "nobuffer+discardcorrupt",
            "-flags", "low_delay",
            "-f", "sbc",
            "-i", "pipe:0",
            "-acodec", "pcm_s16le",
            "-ar", String(Int(sampleRate)),
            "-ac", String(channels),
            "-f", "s16le",
            "-flush_packets", "1",
            "pipe:1",
        ]
    }

    public static func computeRmsAndPeak(_ pcm: Data) -> (rms: Double, peak: Int) {
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return (0.0, 0) }
        var sumSq: Double = 0
        var peak: Int = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let s = Int(samples[i])
                let absS = s < 0 ? -s : s
                if absS > peak { peak = absS }
                let d = Double(s)
                sumSq += d * d
            }
        }
        return (sqrt(sumSq / Double(sampleCount)), peak)
    }

    public static func rmsToDb(_ value: Double) -> Double {
        guard value > 0.0 else { return -60.0 }
        let db = 20.0 * log10(min(value, 32768.0) / 32768.0)
        return max(-60.0, min(0.0, (db * 10.0).rounded() / 10.0))
    }

    // MARK: - Lifecycle (Lazy start on BLE connect, stop on BLE disconnect/sleep -> 0 MB idle)

    public func start() {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        running = true
        stopping = false
        runGen &+= 1
        let gen = runGen
        _lastError = nil
        restartBackoff = 0.5
        nextRestartAt = 0
        healthySince = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()

        startFFmpeg()
        startHALOutputUnit()
        startWriterLoop(gen: gen)
        startSupervisorTimer()
    }

    public func stop() {
        stateLock.lock()
        if !running && ffmpegProcess == nil && audioUnit == nil {
            stateLock.unlock()
            return
        }
        running = false
        stopping = true
        runGen &+= 1
        let timer = supervisorTimer
        supervisorTimer = nil
        stateLock.unlock()

        recLock.lock()
        recActive = false
        recLock.unlock()

        timer?.cancel()
        queueSemaphore.signal()

        stopHALOutputUnit()
        stopFFmpeg()
        resetTransientState()
        log?.info("audio", "音频管线已关闭（FFmpeg 与 BlackHole 流已释放）")
    }

    public func resetTransientState() {
        ring.clear()
        queueLock.lock()
        writeQueue.removeAll(keepingCapacity: false)
        queueLock.unlock()

        stateLock.lock()
        fragNext = 1
        _rms = 0
        _peakDb = -60.0
        _vadActive = false
        _utteranceStart = 0
        _utteranceSec = 0
        stateLock.unlock()
    }

    // MARK: - CoreAudio HALOutput Unit

    @discardableResult
    private func startHALOutputUnit() -> Bool {
        stopHALOutputUnit()
        guard let bh = CoreAudioDeviceLookup.findBlackHole(refresh: true) else {
            stateLock.lock()
            blackholeReady = false
            _lastError = "未找到有效的 BlackHole 2ch 输出设备（需要 >=2 通道）"
            stateLock.unlock()
            log?.error("audio", "未找到有效的 BlackHole 2ch 输出设备")
            return false
        }

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            setAudioError("找不到 CoreAudio HALOutput 组件")
            return false
        }

        var unitOpt: AudioUnit?
        var status = AudioComponentInstanceNew(comp, &unitOpt)
        guard status == noErr, let unit = unitOpt else {
            setAudioError("创建 HALOutput AudioUnit 失败 (status=\(status))")
            return false
        }

        var devID = bh.deviceID
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            AudioComponentInstanceDispose(unit)
            setAudioError("绑定 BlackHole 2ch 失败 (status=\(status))")
            return false
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(Self.frameBytes),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(Self.frameBytes),
            mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &asbd,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        if status != noErr {
            AudioComponentInstanceDispose(unit)
            setAudioError("设置 CoreAudio PCM 格式失败 (status=\(status))")
            return false
        }

        var cbStruct = AURenderCallbackStruct(
            inputProc: halRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(ring).toOpaque()
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &cbStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        if status != noErr {
            AudioComponentInstanceDispose(unit)
            setAudioError("注册 CoreAudio RenderCallback 失败 (status=\(status))")
            return false
        }

        status = AudioUnitInitialize(unit)
        if status != noErr {
            AudioComponentInstanceDispose(unit)
            setAudioError("AudioUnitInitialize 失败 (status=\(status))")
            return false
        }

        status = AudioOutputUnitStart(unit)
        if status != noErr {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            setAudioError("AudioOutputUnitStart 失败 (status=\(status))")
            return false
        }

        stateLock.lock()
        audioUnit = unit
        blackholeReady = true
        stateLock.unlock()
        log?.info("audio", "CoreAudio HALOutput 已直连 BlackHole 2ch (dev=\(bh.deviceID), 48kHz/2ch)")
        return true
    }

    private func stopHALOutputUnit() {
        stateLock.lock()
        let unit = audioUnit
        audioUnit = nil
        blackholeReady = false
        stateLock.unlock()

        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
    }

    private func setAudioError(_ msg: String) {
        stateLock.lock()
        _lastError = msg
        blackholeReady = false
        stateLock.unlock()
        log?.error("audio", msg)
    }

    // MARK: - Single-Thread Lazy FFmpeg mSBC Decoder

    @discardableResult
    private func startFFmpeg() -> Bool {
        stopFFmpeg()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = Self.buildFFmpegArguments()
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            stateLock.lock()
            ffmpegRunning = false
            _lastError = "FFmpeg 启动失败: \(error.localizedDescription)"
            stateLock.unlock()
            log?.error("audio", "FFmpeg 启动失败: \(error.localizedDescription)")
            return false
        }

        stateLock.lock()
        ffmpegProcess = proc
        stdinPipe = inPipe
        stdoutPipe = outPipe
        stderrPipe = errPipe
        ffmpegRunning = true
        stateLock.unlock()

        log?.info("audio", "FFmpeg mSBC 解码器已就绪 (pid=\(proc.processIdentifier), threads=1)")

        // Dedicated stdout reader
        readerQueue.async { [weak self] in
            self?.runReadLoop(process: proc, handle: outPipe.fileHandleForReading)
        }
        // Dedicated stderr drain (prevents 64KB pipe deadlock!)
        stderrQueue.async { [weak self] in
            self?.runStderrDrain(process: proc, handle: errPipe.fileHandleForReading)
        }
        return true
    }

    private func stopFFmpeg() {
        stateLock.lock()
        let proc = ffmpegProcess
        let inP = stdinPipe
        ffmpegProcess = nil
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
        ffmpegRunning = false
        stateLock.unlock()

        if let inP {
            try? inP.fileHandleForWriting.close()
        }
        if let proc {
            if proc.isRunning {
                proc.terminate()
                let deadline = ProcessInfo.processInfo.systemUptime + 1.0
                while proc.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    usleep(20_000)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
            proc.waitUntilExit()
        }
        // stdout/stderr read handles are closed by their owning reader/stderr queues on EOF
        // (avoids concurrent close()-while-read() FD race).
    }

    private func startWriterLoop(gen: UInt64) {
        writerQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.stateLock.lock()
                let active = self.running && !self.stopping && self.runGen == gen
                self.stateLock.unlock()
                if !active { break }

                _ = self.queueSemaphore.wait(timeout: .now() + .milliseconds(200))

                while true {
                    self.stateLock.lock()
                    let stillGen = self.running && !self.stopping && self.runGen == gen
                    self.stateLock.unlock()
                    if !stillGen { break }

                    self.queueLock.lock()
                    let nextChunk: Data? = self.writeQueue.isEmpty ? nil : self.writeQueue.removeFirst()
                    self.queueLock.unlock()
                    guard let chunk = nextChunk else { break }

                    self.stateLock.lock()
                    let handle = self.stdinPipe?.fileHandleForWriting
                    let ok = self.ffmpegRunning && !self.stopping && self.runGen == gen
                    self.stateLock.unlock()
                    guard ok, let handle else { continue }

                    do {
                        try handle.write(contentsOf: chunk)
                    } catch {
                        self.stateLock.lock()
                        let stillRunning = self.running && !self.stopping && self.runGen == gen
                        if stillRunning {
                            self.ffmpegRunning = false
                        }
                        self.stateLock.unlock()
                        if stillRunning {
                            self.log?.warn("audio", "FFmpeg 写入中断，监督器将重启: \(error.localizedDescription)")
                        }
                        break
                    }
                }
            }
        }
    }

    private func runReadLoop(process: Process, handle: FileHandle) {
        defer { try? handle.close() }
        while true {
            let chunk: Data
            do {
                guard let data = try handle.read(upToCount: 1920), !data.isEmpty else {
                    break
                }
                chunk = data
            } catch {
                break
            }

            let (rms, _) = Self.computeRmsAndPeak(chunk)
            let db = Self.rmsToDb(rms)
            let now = ProcessInfo.processInfo.systemUptime

            stateLock.lock()
            _rms = rms
            if db >= _peakDb || (now - _peakTs) > 1.2 {
                _peakDb = db
                _peakTs = now
            }
            if rms > Double(_vadRmsThreshold) {
                _lastVoiceTs = now
                _vadActive = true
            } else if (now - _lastVoiceTs) > 0.25 {
                _vadActive = false
            }
            stateLock.unlock()

            ring.write(chunk)

            recLock.lock()
            if recActive {
                recChunks.append(chunk)
            }
            recLock.unlock()
        }

        stateLock.lock()
        let isCurrent = (ffmpegProcess === process)
        let stillRunning = running && !stopping
        if isCurrent {
            ffmpegRunning = false
        }
        stateLock.unlock()

        if isCurrent && stillRunning {
            log?.warn("audio", "FFmpeg stdout EOF，触发监督器重启")
        }
    }

    private func runStderrDrain(process: Process, handle: FileHandle) {
        defer { try? handle.close() }
        var buffer = Data()
        while true {
            do {
                guard let data = try handle.read(upToCount: 1024), !data.isEmpty else {
                    break
                }
                buffer.append(data)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    let text = String(decoding: lineData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        stateLock.lock()
                        let suppress = stopping || (ffmpegProcess !== process)
                        stateLock.unlock()
                        if !suppress {
                            log?.warn("audio", "[ffmpeg] \(text)")
                        }
                    }
                }
                if buffer.count > 8192 {
                    buffer.removeAll(keepingCapacity: false)
                }
            } catch {
                break
            }
        }
    }

    private func startSupervisorTimer() {
        let timer = DispatchSource.makeTimerSource(queue: supervisorQueue)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        timer.setEventHandler { [weak self] in
            self?.supervisorTick()
        }
        stateLock.lock()
        supervisorTimer?.cancel()
        supervisorTimer = timer
        stateLock.unlock()
        timer.resume()
    }

    private func supervisorTick() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        guard running && !stopping else {
            stateLock.unlock()
            return
        }
        // Decay meter cleanly when packets stop arriving
        if _lastPacketTs > 0 && (now - _lastPacketTs) > 0.2 {
            _rms = 0
            _vadActive = false
            if (now - _peakTs) > 1.2 {
                _peakDb = -60.0
            }
            if (now - _lastPacketTs) > 0.6 {
                _utteranceStart = 0
                _utteranceSec = 0
            }
        }
        let needFFmpeg = (ffmpegProcess == nil || !(ffmpegProcess?.isRunning ?? false) || !ffmpegRunning)
        let needHAL = (audioUnit == nil || !blackholeReady)
        let allowRestart = now >= nextRestartAt
        let backoff = restartBackoff
        if !needFFmpeg && !needHAL {
            if (now - healthySince) > 10.0 {
                restartBackoff = 0.5
            }
            stateLock.unlock()
            return
        }
        if !allowRestart {
            stateLock.unlock()
            return
        }
        healthySince = now
        nextRestartAt = now + backoff
        restartBackoff = min(10.0, backoff * 2.0)
        stateLock.unlock()

        if needFFmpeg {
            log?.warn("audio", "监督器重启 FFmpeg (backoff=\(String(format: "%.1f", backoff))s)")
            startFFmpeg()
        }
        if needHAL {
            log?.warn("audio", "监督器重连 BlackHole 2ch (backoff=\(String(format: "%.1f", backoff))s)")
            startHALOutputUnit()
        }
    }

    // MARK: - BLE 2B00 Packet Feed (Non-blocking)

    /// Reassembles 20B fragments -> 120B packets -> 2x57B mSBC frames without ever blocking BLE_QUEUE.
    @discardableResult
    public func feed(_ data: Data) -> Bool {
        var packetBytes: [UInt8] = Array(data)
        if packetBytes.count == 20 && (packetBytes[0] & 31) == 20 {
            let idx = packetBytes[1]
            if idx == 1 {
                fragNext = 1
            }
            if idx != fragNext || idx < 1 || idx > 7 {
                fragNext = 1
                stateLock.lock()
                _droppedFragments += 1
                stateLock.unlock()
                return false
            }
            let count = (idx == 7) ? 12 : 18
            let start = Int(idx - 1) * 18
            for i in 0..<count {
                fragBuf[start + i] = packetBytes[2 + i]
            }
            fragNext += 1
            if idx < 7 {
                return false
            }
            packetBytes = fragBuf
            fragNext = 1
        }

        guard packetBytes.count == 120 else { return false }

        var sbc = Data()
        sbc.reserveCapacity(114)
        for off in [0, 60] {
            if packetBytes[off] == 1 && packetBytes[off + 2] == 0xAD {
                sbc.append(contentsOf: packetBytes[(off + 2)..<(off + 59)])
            }
        }
        guard !sbc.isEmpty else { return false }

        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        if _utteranceStart == 0 || (now - _lastPacketTs) > 0.6 {
            _utteranceStart = now
        }
        _utteranceSec = ((now - _utteranceStart) * 100.0).rounded() / 100.0
        _frames += 1
        let frameCount = _frames
        let vadNow = _vadActive
        _lastPacketTs = now
        stateLock.unlock()

        var droppedOne = false
        queueLock.lock()
        if writeQueue.count >= maxQueueDepth {
            writeQueue.removeFirst()
            droppedOne = true
        }
        writeQueue.append(sbc)
        queueLock.unlock()
        if droppedOne {
            stateLock.lock()
            _queueDrops += 1
            stateLock.unlock()
        }
        queueSemaphore.signal()

        onPacket?(now, frameCount, vadNow)
        return true
    }

    // MARK: - 5-Second Loopback WAV Recording & Native AVAudioPlayer Playback

    @discardableResult
    public func startRecording(seconds: Double = 5.0) -> Bool {
        let dur = max(1.0, min(seconds, 30.0))
        let now = ProcessInfo.processInfo.systemUptime

        recLock.lock()
        if recActive {
            recLock.unlock()
            return false
        }
        recActive = true
        recChunks.removeAll(keepingCapacity: true)
        recDeadline = now + dur
        recLock.unlock()

        log?.info("audio", "开始 \(Int(dur)) 秒测试录音…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            while ProcessInfo.processInfo.systemUptime < (now + dur) {
                self.recLock.lock()
                let keepGoing = self.recActive
                self.recLock.unlock()
                if !keepGoing { return }
                usleep(50_000)
            }
            self.recLock.lock()
            let chunks = self.recChunks
            self.recChunks.removeAll(keepingCapacity: false)
            self.recActive = false
            self.recDeadline = 0
            self.recLock.unlock()

            var rawPcm = Data()
            let totalBytes = chunks.reduce(0) { $0 + $1.count }
            rawPcm.reserveCapacity(totalBytes)
            for c in chunks { rawPcm.append(c) }

            let fm = FileManager.default
            try? fm.createDirectory(at: self.recordingsDir, withIntermediateDirectories: true)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd-HHmmss"
            let name = "test-\(df.string(from: Date())).wav"
            let outURL = self.recordingsDir.appendingPathComponent(name)

            let wavData = Self.encodeWav(pcm: rawPcm, sampleRate: Int(Self.sampleRate), channels: Self.channels)
            try? wavData.write(to: outURL, options: .atomic)

            let (_, peak) = Self.computeRmsAndPeak(rawPcm)
            let peakDb = Self.rmsToDb(Double(peak))
            let actualDur = (Double(rawPcm.count) / Double(Int(Self.sampleRate) * Self.frameBytes) * 100.0).rounded() / 100.0
            let verdict = (peak > 300 && actualDur >= 0.3) ? "ok" : (peak <= 300 ? "silent" : "short")
            let item = RecordingItem(
                name: name,
                path: outURL,
                sizeBytes: Int64(wavData.count),
                durationSec: actualDur,
                peakDb: peakDb,
                createdAt: Date(),
                verdict: verdict
            )
            self.log?.info("audio", "测试录音完成: \(name) dur=\(actualDur)s peak=\(peakDb)dB verdict=\(verdict)")
            self.onRecordingFinished?(item)
        }
        return true
    }

    public static func encodeWav(pcm: Data, sampleRate: Int, channels: Int) -> Data {
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate * channels * Int(bitsPerSample / 8))
        let blockAlign = UInt16(channels * Int(bitsPerSample / 8))
        let dataSize = UInt32(pcm.count)
        let riffSize = UInt32(36) + dataSize

        var out = Data()
        out.reserveCapacity(44 + pcm.count)
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var leRiff = riffSize.littleEndian
        out.append(Data(bytes: &leRiff, count: 4))
        out.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        out.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        var fmtLen = UInt32(16).littleEndian
        out.append(Data(bytes: &fmtLen, count: 4))
        var audioFmt = UInt16(1).littleEndian // PCM
        out.append(Data(bytes: &audioFmt, count: 2))
        var ch = UInt16(channels).littleEndian
        out.append(Data(bytes: &ch, count: 2))
        var sr = UInt32(sampleRate).littleEndian
        out.append(Data(bytes: &sr, count: 4))
        var br = byteRate.littleEndian
        out.append(Data(bytes: &br, count: 4))
        var ba = blockAlign.littleEndian
        out.append(Data(bytes: &ba, count: 2))
        var bps = bitsPerSample.littleEndian
        out.append(Data(bytes: &bps, count: 2))
        out.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        var ds = dataSize.littleEndian
        out.append(Data(bytes: &ds, count: 4))
        out.append(pcm)
        return out
    }

    public func recordingURL(named name: String) -> URL? {
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              name.hasSuffix(".wav") else {
            return nil
        }
        let base = recordingsDir.standardizedFileURL
        let candidate = base.appendingPathComponent(name).standardizedFileURL
        guard candidate.deletingLastPathComponent() == base,
              FileManager.default.fileExists(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    public func listRecordings() -> [RecordingItem] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: recordingsDir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let wavURLs = urls
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }

        var items: [RecordingItem] = []
        for url in wavURLs {
            let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(rv?.fileSize ?? 0)
            let mtime = rv?.contentModificationDate ?? Date()
            var dur: Double = 0
            var peakDb: Double = -60.0
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 44 {
                let pcm = data.subdata(in: 44..<min(data.count, 44 + 48_000 * 4 * 15))
                dur = (Double(data.count - 44) / Double(Int(Self.sampleRate) * Self.frameBytes) * 100.0).rounded() / 100.0
                let (_, peak) = Self.computeRmsAndPeak(pcm)
                peakDb = Self.rmsToDb(Double(peak))
            }
            let verdict = (peakDb > -40.0 && dur >= 0.3) ? "ok" : "silent"
            items.append(
                RecordingItem(
                    name: url.lastPathComponent,
                    path: url,
                    sizeBytes: size,
                    durationSec: dur,
                    peakDb: peakDb,
                    createdAt: mtime,
                    verdict: verdict
                )
            )
        }
        return items
    }

    @discardableResult
    public func deleteRecording(name: String) -> Bool {
        guard let url = recordingURL(named: name) else { return false }
        if playingName == name {
            stopPlayback()
        }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    public func revealRecording(name: String) {
        guard let url = recordingURL(named: name) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @discardableResult
    public func playRecording(name: String) -> Bool {
        stopPlayback()
        guard let url = recordingURL(named: name) else { return false }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            if p.play() {
                player = p
                playingName = name
                onPlaybackChanged?(name)
                return true
            }
        } catch {
            log?.warn("audio", "播放录音失败: \(error.localizedDescription)")
        }
        return false
    }

    public func stopPlayback() {
        player?.stop()
        player = nil
        if playingName != nil {
            playingName = nil
            onPlaybackChanged?(nil)
        }
    }

    public var currentPlayingRecording: String? {
        playingName
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        self.player = nil
        playingName = nil
        onPlaybackChanged?(nil)
    }

    // MARK: - Telemetry

    public func telemetry() -> AudioTelemetry {
        let now = ProcessInfo.processInfo.systemUptime
        recLock.lock()
        let isRec = recActive
        let remRec = isRec ? max(0.0, ((recDeadline - now) * 10.0).rounded() / 10.0) : 0.0
        recLock.unlock()

        stateLock.lock()
        let isRunning = running
        var rms = _rms
        var peakDb = _peakDb
        var vad = _vadActive
        var utt = _utteranceSec
        if _lastPacketTs > 0 && (now - _lastPacketTs) > 0.25 {
            rms = 0
            vad = false
            if (now - _peakTs) > 1.2 { peakDb = -60.0 }
            if (now - _lastPacketTs) > 0.6 { utt = 0 }
        }
        let frames = _frames
        let ffOk = ffmpegRunning && (ffmpegProcess?.isRunning ?? false)
        let runningBhReady = blackholeReady && audioUnit != nil
        let err = _lastError
        stateLock.unlock()

        // Query CoreAudio outside stateLock so HAL IPC never blocks BLE_QUEUE feed().
        let bhReady = isRunning ? runningBhReady : (CoreAudioDeviceLookup.findBlackHole() != nil)

        return AudioTelemetry(
            rms: rms,
            peakDb: peakDb,
            vadActive: vad,
            utteranceSec: utt,
            frames: frames,
            underflows: ring.underflows,
            overflows: ring.overflows,
            blackholeReady: bhReady,
            ffmpegRunning: ffOk,
            recording: isRec,
            recordingRemainingSec: remRec,
            lastError: err
        )
    }
}
