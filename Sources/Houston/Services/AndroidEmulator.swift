import HoustonChatUI
import HoustonChatEngine
import AppKit
import AVFoundation
import CoreMedia

/// One Android Virtual Device, running or not.
struct AndroidDeviceInfo: Identifiable, Hashable, Sendable {
    let avd: String
    let name: String
    /// "Android 16"
    let runtime: String
    /// `emulator-5554` while it runs and has finished booting.
    var serial: String?
    /// The panel's selection key, shared with iOS udids.
    var id: String { AndroidStore.idPrefix + avd }
    var booted: Bool { serial != nil }
}

/// The embedded Android emulator (2026-12-16). The emulator has no view
/// to host (unlike SimulatorKit's), so Houston runs it WINDOWLESS and
/// draws the screen itself: scrcpy's server (bundled, Apache-2.0) runs
/// on the device, streams H.264 over an `adb forward` socket, and takes
/// touches and keys on a second socket. Devices and boot go through the
/// SDK's own `emulator` / `adb`. Protocol per scrcpy v5.1's server
/// source, verified live against an Android 16 AVD.
@MainActor
final class AndroidStore: ObservableObject {
    static let shared = AndroidStore()
    nonisolated static let idPrefix = "android:"

    @Published private(set) var devices: [AndroidDeviceInfo] = []
    /// AVD names with a boot or shutdown in flight.
    @Published private(set) var pending: Set<String> = []
    @Published private(set) var problem: String?

    private var refreshing = false
    private var sessions: [String: AndroidScreenSession] = [:]

    /// The SDK: `ANDROID_HOME` / `ANDROID_SDK_ROOT`, else Android
    /// Studio's default location. Needs both `adb` and `emulator`.
    nonisolated static let sdkRoot: String? = {
        let env = ProcessInfo.processInfo.environment
        let candidates = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"],
                          NSHomeDirectory() + "/Library/Android/sdk"].compactMap { $0 }
        return candidates.first {
            FileManager.default.isExecutableFile(atPath: $0 + "/platform-tools/adb")
                && FileManager.default.isExecutableFile(atPath: $0 + "/emulator/emulator")
        }
    }()

    nonisolated static var adb: String? { sdkRoot.map { $0 + "/platform-tools/adb" } }
    nonisolated static var emulator: String? { sdkRoot.map { $0 + "/emulator/emulator" } }

    var sdkInstalled: Bool { Self.sdkRoot != nil }

    func device(_ id: String?) -> AndroidDeviceInfo? {
        guard let id, id.hasPrefix(Self.idPrefix) else { return nil }
        return devices.first { $0.id == id }
    }

    func refresh() {
        guard sdkInstalled, !refreshing else { return }
        refreshing = true
        Task.detached {
            let list = Self.scan()
            await MainActor.run {
                self.refreshing = false
                guard let list else { return }
                self.devices = list
                // A device that stopped takes its stream with it.
                let live = Set(list.compactMap(\.serial))
                for serial in self.sessions.keys where !live.contains(serial) {
                    self.sessions.removeValue(forKey: serial)?.stop()
                }
            }
        }
    }

    /// Starts the AVD windowless and waits for Android to finish booting.
    func boot(_ device: AndroidDeviceInfo) {
        guard let emulator = Self.emulator, let adb = Self.adb,
              !pending.contains(device.avd) else { return }
        pending.insert(device.avd)
        problem = nil
        let avd = device.avd
        Task.detached {
            let log = Self.logURL(avd)
            try? FileManager.default.createDirectory(
                at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: emulator)
            task.arguments = ["-avd", avd, "-no-window", "-no-audio", "-no-boot-anim"]
            task.environment = Self.environment
            if let handle = try? FileHandle(forWritingTo: log) {
                task.standardOutput = handle
                task.standardError = handle
            }
            var failure: String?
            // Already running (started outside Houston, or a scan that
            // missed it): adopt it. A second instance of one AVD refuses
            // to start.
            let adopted = Self.serials(adb: adb).contains { Self.avdName(adb: adb, serial: $0) == avd }
            do {
                if !adopted { try task.run() }
                // Wait for its serial, then for the boot to complete.
                let deadline = Date().addingTimeInterval(240)
                var booted = false
                while Date() < deadline, adopted || task.isRunning {
                    if let serial = Self.serials(adb: adb).first(where: {
                        Self.avdName(adb: adb, serial: $0) == avd
                    }), Self.run(adb, ["-s", serial, "shell", "getprop", "sys.boot_completed"])?
                        .trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                        booted = true
                        break
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                if !booted {
                    failure = adopted || task.isRunning
                        ? "\(avd) is taking too long to start."
                        : "The emulator quit while starting. See its log."
                }
            } catch {
                failure = "Couldn't start the emulator: \(error.localizedDescription)"
            }
            await MainActor.run {
                self.pending.remove(avd)
                self.problem = failure
                self.refresh()
            }
        }
    }

    func shutdown(_ device: AndroidDeviceInfo) {
        guard let adb = Self.adb, let serial = device.serial,
              !pending.contains(device.avd) else { return }
        pending.insert(device.avd)
        sessions.removeValue(forKey: serial)?.stop()
        let avd = device.avd
        Task.detached {
            _ = Self.run(adb, ["-s", serial, "emu", "kill"])
            // The serial drops from `adb devices` a moment after.
            for _ in 0..<20 where Self.serials(adb: adb).contains(serial) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            await MainActor.run {
                self.pending.remove(avd)
                self.refresh()
            }
        }
    }

    /// The device's live stream, one per boot, reused across panel opens.
    func session(for serial: String) -> AndroidScreenSession? {
        if let existing = sessions[serial], !existing.ended { return existing }
        guard let adb = Self.adb,
              let server = Bundle.module.url(forResource: "scrcpy-server", withExtension: nil,
                                             subdirectory: "android") else { return nil }
        let session = AndroidScreenSession(serial: serial, adb: adb, serverJar: server)
        sessions[serial] = session
        session.start()
        return session
    }

    func sendNavigation(_ key: AndroidScreenSession.NavKey, serial: String) {
        sessions[serial]?.press(key)
    }

    // MARK: - SDK tools

    nonisolated static func logURL(_ avd: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Houston/android-emulator/\(avd).log")
    }

    nonisolated private static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        if let sdkRoot {
            env["ANDROID_HOME"] = sdkRoot
            env["ANDROID_SDK_ROOT"] = sdkRoot
        }
        return env
    }

    nonisolated private static func scan() -> [AndroidDeviceInfo]? {
        guard let emulator, let adb,
              let out = run(emulator, ["-list-avds"]) else { return nil }
        let avds = out.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.isEmpty && !$0.hasPrefix("INFO") && !$0.contains(" ") }
        // Only fully booted emulators count as running.
        var running: [String: String] = [:]
        for serial in serials(adb: adb) {
            guard run(adb, ["-s", serial, "shell", "getprop", "sys.boot_completed"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "1",
                let name = avdName(adb: adb, serial: serial) else { continue }
            running[name] = serial
        }
        return avds.map { avd in
            let config = readConfig(avd)
            return AndroidDeviceInfo(
                avd: avd,
                name: config["avd.ini.displayname"] ?? avd.replacingOccurrences(of: "_", with: " "),
                runtime: runtimeLabel(config["image.sysdir.1"]),
                serial: running[avd]
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Emulator serials `adb` sees as online.
    nonisolated private static func serials(adb: String) -> [String] {
        guard let out = run(adb, ["devices"]) else { return [] }
        return out.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 2, parts[1] == "device",
                  parts[0].hasPrefix("emulator-") else { return nil }
            return String(parts[0])
        }
    }

    nonisolated private static func avdName(adb: String, serial: String) -> String? {
        run(adb, ["-s", serial, "emu", "avd", "name"])?
            .split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    nonisolated private static func readConfig(_ avd: String) -> [String: String] {
        let path = NSHomeDirectory() + "/.android/avd/\(avd).avd/config.ini"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            result[line[..<eq].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        }
        return result
    }

    /// "system-images/android-36/default/arm64-v8a/" → "Android 16".
    nonisolated static func runtimeLabel(_ sysdir: String?) -> String {
        guard let sysdir,
              let part = sysdir.split(separator: "/").first(where: { $0.hasPrefix("android-") }),
              let api = Int(part.dropFirst("android-".count)) else { return "Android" }
        // API 24 = Android 7 … API 33 = 13, then one API per release.
        let versions: [Int: String] = [
            24: "7", 25: "7.1", 26: "8", 27: "8.1", 28: "9", 29: "10", 30: "11",
            31: "12", 32: "12L", 33: "13", 34: "14", 35: "15", 36: "16",
        ]
        if let version = versions[api] { return "Android \(version)" }
        return api > 36 ? "Android \(api - 20)" : "API \(api)"
    }

    nonisolated static func run(_ tool: String, _ args: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = args
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    private var androidProjects: [String: Bool] = [:]

    /// `isAndroidProject`, remembered (the top bar asks on every render).
    func isAndroidProject(_ path: String) -> Bool {
        if let known = androidProjects[path] { return known }
        let answer = Self.isAndroidProject(path)
        androidProjects[path] = answer
        return answer
    }

    /// A Gradle Android project, or a React Native / Expo / Flutter one.
    nonisolated static func isAndroidProject(_ path: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return false
        }
        let markers = ["settings.gradle", "settings.gradle.kts", "build.gradle",
                       "build.gradle.kts", "android", "app.json", "pubspec.yaml"]
        return names.contains { markers.contains($0) }
    }
}

/// One device's screen stream: the scrcpy server on the device, two
/// local sockets through `adb forward`, H.264 into an
/// `AVSampleBufferDisplayLayer`, input written back as scrcpy control
/// messages.
final class AndroidScreenSession: @unchecked Sendable {
    enum NavKey { case back, home, recents }

    let serial: String
    private let adb: String
    private let serverJar: URL
    /// The layer frames are drawn into; the view hosts it.
    let layer = AVSampleBufferDisplayLayer()

    private let lock = NSLock()
    private var videoFD: Int32 = -1
    private var controlFD: Int32 = -1
    private var server: Process?
    private var port: UInt16 = 0
    private var _size = CGSize.zero
    private var _ended = false
    private var _frames = 0
    private let writes = DispatchQueue(label: "houston.android.control")

    /// The stream's frame size in device pixels; touches are addressed
    /// in it (the server drops events sent for any other size).
    var videoSize: CGSize { lock.withLock { _size } }
    var ended: Bool { lock.withLock { _ended } }
    /// Frames handed to the layer so far (the self-test reads it).
    var frames: Int { lock.withLock { _frames } }
    /// Main thread: the stream's size changed (first frame, rotation).
    var onSize: (@MainActor (CGSize) -> Void)?
    /// Main thread: the stream ended, with a reason when it failed.
    var onEnd: (@MainActor (String?) -> Void)?

    private static let serverPath = "/data/local/tmp/houston-scrcpy.jar"
    private static let serverVersion = "5.1"

    init(serial: String, adb: String, serverJar: URL) {
        self.serial = serial
        self.adb = adb
        self.serverJar = serverJar
        layer.videoGravity = .resizeAspect
    }

    func start() {
        Thread.detachNewThread { [self] in
            let failure = connectAndStream()
            finish(failure)
        }
    }

    func stop() {
        finish(nil)
    }

    private func finish(_ failure: String?) {
        let (fds, process, wasEnded): ([Int32], Process?, Bool) = lock.withLock {
            let result = ([videoFD, controlFD], server, _ended)
            videoFD = -1
            controlFD = -1
            server = nil
            _ended = true
            return result
        }
        for fd in fds where fd >= 0 { close(fd) }
        process?.terminate()
        if port != 0 {
            _ = AndroidStore.run(adb, ["-s", serial, "forward", "--remove", "tcp:\(port)"])
        }
        guard !wasEnded else { return }
        let callback = onEnd
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(failure) } }
    }

    // MARK: Stream

    /// Runs until the stream ends; returns why when it failed.
    private func connectAndStream() -> String? {
        guard AndroidStore.run(adb, ["-s", serial, "push", serverJar.path, Self.serverPath]) != nil else {
            return "Couldn't copy the screen server to the device."
        }
        let scid = String(format: "%08x", UInt32.random(in: 1..<0x7fff_ffff))
        guard let port = Self.freePort() else { return "No free local port." }
        self.port = port
        guard AndroidStore.run(adb, ["-s", serial, "forward", "tcp:\(port)",
                                     "localabstract:scrcpy_\(scid)"]) != nil else {
            return "adb couldn't forward the screen socket."
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = [
            "-s", serial, "shell",
            "CLASSPATH=\(Self.serverPath)", "app_process", "/", "com.genymobile.scrcpy.Server",
            Self.serverVersion, "scid=\(scid)", "log_level=warn", "tunnel_forward=true",
            "audio=false", "control=true", "video_codec=h264", "max_size=1280",
            "clipboard_autosync=false", "cleanup=true",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "Couldn't start the screen server." }
        lock.withLock { server = process }

        // The forward accepts before the server listens: a connection
        // that closes without the dummy byte means "not yet".
        var video: Int32 = -1
        for _ in 0..<100 {
            if ended { return nil }
            let fd = Self.connect(port: port)
            if fd >= 0, Self.readExactly(fd, 1) != nil {
                video = fd
                break
            }
            if fd >= 0 { close(fd) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard video >= 0 else { return "The screen server didn't answer." }
        let control = Self.connect(port: port)
        guard control >= 0 else {
            close(video)
            return "Couldn't open the input channel."
        }
        lock.withLock {
            videoFD = video
            controlFD = control
        }

        // 64-byte device name, then the codec id.
        guard Self.readExactly(video, 64) != nil,
              let codec = Self.readExactly(video, 4) else { return streamGone() }
        guard codec == Data("h264".utf8) else {
            return "The device couldn't encode its screen (\(codec.map { String($0) }.joined(separator: " ")))."
        }

        var format: CMVideoFormatDescription?
        while !ended {
            guard let header = Self.readExactly(video, 12) else { return streamGone() }
            if header[0] & 0x80 != 0 {
                // Session meta: a new size (first frame, rotation).
                let size = CGSize(width: Int(Self.u32(header, 4)), height: Int(Self.u32(header, 8)))
                lock.withLock { _size = size }
                let callback = onSize
                DispatchQueue.main.async { MainActor.assumeIsolated { callback?(size) } }
                continue
            }
            let flags = Self.u64(header, 0)
            let length = Int(Self.u32(header, 8))
            guard length > 0, length < 64 << 20,
                  let payload = Self.readExactly(video, length) else { return streamGone() }
            let units = Self.nalUnits(payload)
            if flags & (1 << 62) != 0 {
                format = Self.formatDescription(units) ?? format
                continue
            }
            guard let format, let sample = Self.sampleBuffer(units, format: format) else { continue }
            lock.withLock { _frames += 1 }
            let layer = self.layer
            nonisolated(unsafe) let frame = sample
            DispatchQueue.main.async {
                if layer.status == .failed { layer.flush() }
                layer.enqueue(frame)
            }
        }
        return nil
    }

    private func streamGone() -> String? {
        ended ? nil : "The device's screen stream stopped."
    }

    // MARK: Input

    /// Touch at a point in video pixels. action: 0 down, 1 up, 2 move.
    func touch(_ action: UInt8, at point: CGPoint) {
        let size = videoSize
        guard size.width > 0 else { return }
        var message = Data([2, action])
        message.append(Self.be(Int64(-2)))     // a generic finger
        appendPosition(&message, point, size)
        message.append(Self.be(UInt16(action == 1 ? 0 : 0xffff)))  // pressure
        message.append(Self.be(Int32(0)))      // action button
        message.append(Self.be(Int32(0)))      // buttons
        send(message)
    }

    /// Wheel scroll at a point; amounts in scrcpy's [-16, 16] range.
    func scroll(at point: CGPoint, dx: CGFloat, dy: CGFloat) {
        let size = videoSize
        guard size.width > 0 else { return }
        func fixed(_ v: CGFloat) -> Int16 {
            Int16(max(-32768, min(32767, (v / 16 * 32768).rounded())))
        }
        var message = Data([3])
        appendPosition(&message, point, size)
        message.append(Self.be(fixed(dx)))
        message.append(Self.be(fixed(dy)))
        message.append(Self.be(Int32(0)))
        send(message)
    }

    func key(_ keycode: Int32, meta: Int32 = 0) {
        for action: UInt8 in [0, 1] {
            var message = Data([0, action])
            message.append(Self.be(keycode))
            message.append(Self.be(Int32(0)))  // repeat
            message.append(Self.be(meta))
            send(message)
        }
    }

    func text(_ string: String) {
        // The server caps injected text at 300 bytes per message.
        var rest = Substring(string)
        while !rest.isEmpty {
            var chunk = ""
            while let c = rest.first, chunk.utf8.count + String(c).utf8.count <= 300 {
                chunk.append(c)
                rest = rest.dropFirst()
            }
            var message = Data([1])
            message.append(Self.be(UInt32(chunk.utf8.count)))
            message.append(Data(chunk.utf8))
            send(message)
        }
    }

    func press(_ nav: NavKey) {
        switch nav {
        case .back: key(4)
        case .home: key(3)
        case .recents: key(187)
        }
    }

    private func appendPosition(_ message: inout Data, _ point: CGPoint, _ size: CGSize) {
        message.append(Self.be(Int32(point.x.rounded())))
        message.append(Self.be(Int32(point.y.rounded())))
        message.append(Self.be(UInt16(size.width)))
        message.append(Self.be(UInt16(size.height)))
    }

    private func send(_ message: Data) {
        writes.async { [self] in
            let fd = lock.withLock { controlFD }
            guard fd >= 0 else { return }
            message.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n <= 0 { return }
                    offset += n
                }
            }
        }
    }

    // MARK: H.264

    /// Annex-B → NAL units (start codes stripped).
    static func nalUnits(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        let n = bytes.count
        var units: [Data] = []
        var start = -1
        var i = 0
        while i + 2 < n {
            var code = 0
            if i + 3 < n, bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 0, bytes[i + 3] == 1 {
                code = 4
            } else if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                code = 3
            }
            if code > 0 {
                if start >= 0, i > start { units.append(Data(bytes[start..<i])) }
                i += code
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n {
            units.append(Data(bytes[start..<n]))
        } else if start < 0, n > 0 {
            units.append(data)
        }
        return units
    }

    private static func formatDescription(_ units: [Data]) -> CMVideoFormatDescription? {
        guard let sps = units.first(where: { $0.first.map { $0 & 0x1f == 7 } == true }),
              let pps = units.first(where: { $0.first.map { $0 & 0x1f == 8 } == true }) else {
            return nil
        }
        var format: CMVideoFormatDescription?
        let spsBytes = [UInt8](sps)
        let ppsBytes = [UInt8](pps)
        spsBytes.withUnsafeBufferPointer { s in
            ppsBytes.withUnsafeBufferPointer { p in
                let pointers = [s.baseAddress!, p.baseAddress!]
                let sizes = [spsBytes.count, ppsBytes.count]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format
                )
            }
        }
        return format
    }

    /// NAL units → one AVCC sample, shown as soon as it decodes.
    private static func sampleBuffer(_ units: [Data], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var avcc = Data()
        for unit in units {
            guard let type = unit.first.map({ $0 & 0x1f }), ![7, 8, 9].contains(type) else { continue }
            avcc.append(be(UInt32(unit.count)))
            avcc.append(unit)
        }
        guard !avcc.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: avcc.count
            )
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }

    // MARK: Sockets + bytes

    private static func freePort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        guard bound == 0 else { return nil }
        let named = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return named == 0 ? UInt16(bigEndian: addr.sin_port) : nil
    }

    private static func connect(port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var noDelay: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = port.bigEndian
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            while offset < count {
                let n = read(fd, raw.baseAddress! + offset, count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        return ok ? data : nil
    }

    private static func u32(_ d: Data, _ at: Int) -> UInt32 {
        d[d.startIndex + at ..< d.startIndex + at + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func u64(_ d: Data, _ at: Int) -> UInt64 {
        d[d.startIndex + at ..< d.startIndex + at + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }

    static func be<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// The screen: the stream's layer fitted into the panel with rounded
/// corners, mouse as a finger, wheel as scroll, typing as text/keys.
final class AndroidScreenHost: NSView {
    private(set) var session: AndroidScreenSession?
    private var videoRect = CGRect.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    func show(_ session: AndroidScreenSession?) {
        guard session !== self.session else { return }
        self.session?.layer.removeFromSuperlayer()
        self.session = session
        if let session {
            session.onSize = { [weak self] _ in self?.needsLayout = true }
            layer?.addSublayer(session.layer)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let session else { return }
        var natural = session.videoSize
        if natural.width <= 0 { natural = CGSize(width: 576, height: 1280) }
        let scale = min(bounds.width / natural.width, bounds.height / natural.height)
        let size = CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        videoRect = CGRect(
            x: ((bounds.width - size.width) / 2).rounded(), y: 0,
            width: size.width, height: size.height
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        session.layer.frame = videoRect
        session.layer.cornerRadius = (size.width * 0.07).rounded()
        session.layer.masksToBounds = true
        session.layer.backgroundColor = NSColor.black.cgColor
        CATransaction.commit()
    }

    /// A view point → device video pixels (nil outside the screen).
    private func devicePoint(_ event: NSEvent, clamp: Bool = false) -> CGPoint? {
        guard let session, videoRect.width > 0 else { return nil }
        var p = convert(event.locationInWindow, from: nil)
        if clamp {
            p.x = min(max(p.x, videoRect.minX), videoRect.maxX - 1)
            p.y = min(max(p.y, videoRect.minY), videoRect.maxY - 1)
        } else if !videoRect.contains(p) {
            return nil
        }
        let size = session.videoSize
        return CGPoint(
            x: (p.x - videoRect.minX) / videoRect.width * size.width,
            y: (p.y - videoRect.minY) / videoRect.height * size.height
        )
    }

    private var touching = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let p = devicePoint(event) else { return }
        touching = true
        session?.touch(0, at: p)
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching, let p = devicePoint(event, clamp: true) else { return }
        session?.touch(2, at: p)
    }

    override func mouseUp(with event: NSEvent) {
        guard touching, let p = devicePoint(event, clamp: true) else { return }
        touching = false
        session?.touch(1, at: p)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let p = devicePoint(event) else { return }
        // Trackpads report pixels; a notch of a wheel is ~1 line.
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 / 40 : 1
        let dx = max(-16, min(16, event.scrollingDeltaX * factor))
        let dy = max(-16, min(16, event.scrollingDeltaY * factor))
        guard dx != 0 || dy != 0 else { return }
        session?.scroll(at: p, dx: dx, dy: dy)
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        // macOS virtual key → Android KeyEvent code.
        let keys: [UInt16: Int32] = [
            51: 67, 117: 112, 36: 66, 76: 66, 48: 61, 53: 111,
            126: 19, 125: 20, 123: 21, 124: 22, 115: 122, 119: 123, 116: 92, 121: 93,
        ]
        if let code = keys[event.keyCode] {
            session.key(code)
            return
        }
        let mods = event.modifierFlags.intersection([.command, .control])
        guard mods.isEmpty, let chars = event.characters, !chars.isEmpty else {
            super.keyDown(with: event)
            return
        }
        session.text(chars)
    }
}

/// The Android half of `HOUSTON_SIM_SELFTEST`: the pure parts always;
/// with a booted emulator, a real stream (frames decode) and input (a
/// Home press and a tap reach the device's input dispatcher).
@MainActor
enum AndroidSelfTest {
    static func run(_ check: (Bool, String) -> Void) -> Int {
        var failures = 0
        func expect(_ ok: Bool, _ what: String) {
            check(ok, what)
            if !ok { failures += 1 }
        }
        expect(AndroidStore.runtimeLabel("system-images/android-36/default/arm64-v8a/") == "Android 16",
               "android: runtime label")
        let stream = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5])
        let units = AndroidScreenSession.nalUnits(stream)
        expect(units.map { $0.first ?? 0 } == [0x67, 0x68, 0x65] && units[2].count == 3,
               "android: Annex-B split (3- and 4-byte start codes)")

        guard let adb = AndroidStore.adb else {
            print("skip no Android SDK")
            return failures
        }
        // HOUSTON_ANDROID_BOOT=<avd>: Houston's own boot path, from cold.
        if let avd = ProcessInfo.processInfo.environment["HOUSTON_ANDROID_BOOT"] {
            let store = AndroidStore.shared
            func waitForScan() {
                store.refresh()
                let until = Date().addingTimeInterval(20)
                repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
                while store.devices.first(where: { $0.avd == avd }) == nil && Date() < until
                RunLoop.main.run(until: Date().addingTimeInterval(3))
            }
            waitForScan()
            if let device = store.devices.first(where: { $0.avd == avd }), device.booted {
                store.shutdown(device)
                let until = Date().addingTimeInterval(30)
                while store.pending.contains(avd), Date() < until {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                }
                waitForScan()
                expect(store.devices.first { $0.avd == avd }?.booted == false, "android: shutdown")
            }
            guard let device = store.devices.first(where: { $0.avd == avd }) else {
                expect(false, "android: \(avd) listed")
                return failures
            }
            let started = Date()
            store.boot(device)
            while store.pending.contains(avd), Date().timeIntervalSince(started) < 260 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            }
            waitForScan()
            expect(store.devices.first { $0.avd == avd }?.booted == true,
                   "android: boot in \(Int(Date().timeIntervalSince(started)))s \(store.problem ?? "")")
        }
        let serials = (AndroidStore.run(adb, ["devices"]) ?? "").split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(separator: "\t")
            return parts.count == 2 && parts[1] == "device" && parts[0].hasPrefix("emulator-")
                ? String(parts[0]) : nil
        }
        guard let serial = serials.first else {
            print("skip no running Android emulator")
            return failures
        }
        guard let session = AndroidStore.shared.session(for: serial) else {
            expect(false, "android: session (bundled scrcpy-server missing?)")
            return failures
        }
        let deadline = Date().addingTimeInterval(15)
        while session.frames < 3, !session.ended, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let size = session.videoSize
        expect(size.width > 0 && size.height > size.width, "android: stream size \(size)")
        expect(session.frames >= 1, "android: frames decoded into the layer (\(session.frames))")

        // Input: Home, then a tap at a quarter of the screen. The input
        // dispatcher's RecentQueue lists injected events in DISPLAY
        // pixels, so the tap's point there proves the scaling too.
        session.press(.home)
        let tap = CGPoint(x: size.width / 4, y: size.height / 4)
        session.touch(0, at: tap)
        session.touch(1, at: tap)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let input = AndroidStore.run(adb, ["-s", serial, "shell", "dumpsys", "input"]) ?? ""
        expect(input.contains("keyCode=HOME(3)"), "android: Home key reached the device")
        let physical = (AndroidStore.run(adb, ["-s", serial, "shell", "wm", "size"]) ?? "")
            .split(separator: " ").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.split(separator: "x").compactMap { Double($0) } } ?? []
        if physical.count == 2 {
            let expected = String(format: "(%.1f, %.1f)", physical[0] / 4, physical[1] / 4)
            expect(input.contains("action=UP") && input.contains(expected),
                   "android: tap reached the device at \(expected)")
        } else {
            expect(false, "android: read the display size")
        }
        session.stop()
        return failures
    }
}
