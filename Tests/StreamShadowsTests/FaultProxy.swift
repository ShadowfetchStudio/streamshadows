import Foundation
import Darwin

/// A loopback TCP proxy that injects network faults between a publisher and a
/// local receiver. Every fault is local: nothing leaves 127.0.0.1.
final class FaultProxy: @unchecked Sendable {
    enum Mode: Equatable, Sendable {
        /// Forward everything.
        case pass
        /// Forward publisher bytes at most this fast; the TCP window fills behind it.
        case throttle(bytesPerSecond: Int)
        /// Keep sockets open and stop reading both ways, like a link that goes silent.
        case stall
        /// Accept new connections and reset them at once, like a refused port.
        case refuse
    }

    private let lock = NSLock()
    private let listener: Int32
    private let target: UInt16
    private var mode: Mode = .pass // lock
    private var sockets: Set<Int32> = [] // lock
    private var closed = false // lock
    private(set) var port: UInt16 = 0
    private var counters = (accepted: 0, resets: 0, forwarded: 0) // lock

    /// Bytes the proxy accepts before the publisher must wait, inherited by accepted sockets.
    static let receiveWindow = 64 * 1024

    init(forwardingTo target: UInt16) throws {
        self.target = target
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.EMFILE) }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        // Loopback otherwise auto-tunes the receive window to megabytes, which hides a stall or a
        // slow link from the publisher. A real path keeps unacknowledged bytes in the sender's queue.
        var window = Int32(Self.receiveWindow)
        setsockopt(listener, SOL_SOCKET, SO_RCVBUF, &window, socklen_t(MemoryLayout<Int32>.size))
        var address = Self.loopback(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, size) == 0 && listen(listener, 16) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { Darwin.close(listener); throw POSIXError(.EADDRINUSE) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    var stats: (accepted: Int, resets: Int, forwarded: Int) { lock.withLock { counters } }

    func set(_ next: Mode) { lock.withLock { mode = next } }

    /// Reset every open connection with an RST, like a router dropping NAT state.
    func resetAll() {
        let open = lock.withLock { () -> Set<Int32> in
            counters.resets += sockets.count
            defer { sockets.removeAll() }
            return sockets
        }
        for fd in open { Self.abort(fd) }
    }

    func stop() {
        let open = lock.withLock { () -> Set<Int32> in
            closed = true
            defer { sockets.removeAll() }
            return sockets
        }
        shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
        for fd in open { Self.abort(fd) }
    }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func abort(_ fd: Int32) {
        var linger = Darwin.linger(l_onoff: 1, l_linger: 0)
        setsockopt(fd, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
        Darwin.close(fd)
    }

    private func current() -> (Mode, Bool) { lock.withLock { (mode, closed) } }

    private func acceptLoop() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            var yes: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            let (mode, closed) = current()
            if closed { Self.abort(client); return }
            lock.withLock { counters.accepted += 1 }
            if mode == .refuse {
                lock.withLock { counters.resets += 1 }
                Self.abort(client)
                continue
            }
            Thread.detachNewThread { [self] in connect(client) }
        }
    }

    /// The receiver restarts between publisher connections, so retry its port briefly.
    private func connect(_ client: Int32) {
        var upstream: Int32 = -1
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var address = Self.loopback(port: target)
            let ok = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
            if ok { upstream = fd; break }
            Darwin.close(fd)
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard upstream >= 0 else { Self.abort(client); return }
        var yes: Int32 = 1
        setsockopt(upstream, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let registered = lock.withLock { () -> Bool in
            guard !closed else { return false }
            sockets.insert(client)
            sockets.insert(upstream)
            return true
        }
        let server = upstream
        guard registered else { Self.abort(client); Self.abort(server); return }
        Thread.detachNewThread { [self] in pump(from: server, to: client, publishing: false) }
        pump(from: client, to: server, publishing: true)
    }

    private func pump(from input: Int32, to output: Int32, publishing: Bool) {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var windowStart = Date(), windowBytes = 0
        defer {
            // Whichever direction ends first closes both sockets once.
            let owned = lock.withLock { () -> Bool in
                let had = sockets.contains(input) || sockets.contains(output)
                sockets.remove(input)
                sockets.remove(output)
                return had
            }
            if owned {
                shutdown(input, SHUT_RDWR)
                shutdown(output, SHUT_RDWR)
                Darwin.close(input)
                Darwin.close(output)
            }
        }
        while true {
            let (mode, closed) = current()
            guard !closed, lock.withLock({ sockets.contains(input) }) else { return }
            if mode == .stall {
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            var limit = buffer.count
            if publishing, case .throttle(let rate) = mode {
                let elapsed = Date().timeIntervalSince(windowStart)
                if elapsed >= 1 { windowStart = Date(); windowBytes = 0 }
                let allowed = rate - windowBytes
                guard allowed > 0 else { Thread.sleep(forTimeInterval: 0.02); continue }
                limit = min(limit, allowed)
            }
            var poller = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, 100)
            if ready == 0 { continue }
            if ready < 0 { if errno == EINTR { continue }; return }
            let count = read(input, &buffer, limit)
            guard count > 0 else { return }
            var sent = 0
            while sent < count {
                let written = buffer.withUnsafeBytes { write(output, $0.baseAddress! + sent, count - sent) }
                guard written > 0 else { return }
                sent += written
            }
            windowBytes += count
            if publishing { lock.withLock { counters.forwarded += count } }
        }
    }
}

/// A local RTMP receiver that accepts one publisher per FFmpeg process, so it
/// restarts after each disconnect and writes each connection to its own segment.
final class RestartingReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private let ffmpeg: String
    private let url: String
    private let folder: URL
    private var process: Process? // lock
    private var stopped = false // lock
    private(set) var segments: [URL] = [] // lock

    init(ffmpeg: String, url: String, folder: URL) {
        self.ffmpeg = ffmpeg
        self.url = url
        self.folder = folder
    }

    var files: [URL] { lock.withLock { segments } }

    func start() throws { try launch() }

    private func launch() throws {
        // Start under the lock so stop() either sees this process running or prevents the launch.
        try lock.withLock {
            guard !stopped else { return }
            let file = folder.appendingPathComponent(String(format: "segment-%04d.flv", segments.count))
            segments.append(file)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-nostdin", "-loglevel", "warning", "-rw_timeout", "20000000", "-listen", "1",
                                 "-f", "data", "-raw_packet_size", "1024", "-i", url,
                                 "-map", "0:0", "-c", "copy", "-f", "data", "-flush_packets", "1", file.path]
            FileManager.default.createFile(atPath: file.path + ".log", contents: nil)
            process.standardError = try FileHandle(forWritingTo: URL(fileURLWithPath: file.path + ".log"))
            process.terminationHandler = { [weak self] _ in
                guard let self, !self.lock.withLock({ self.stopped }) else { return }
                try? self.launch()
            }
            try process.run()
            self.process = process
        }
    }

    func stop() {
        let running = lock.withLock { () -> Process? in
            stopped = true
            return process
        }
        if let running, running.isRunning {
            running.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if running.isRunning { kill(running.processIdentifier, SIGKILL) }
            }
            running.waitUntilExit()
        }
    }
}

/// Child processes of this test runner, read through the kernel.
enum ChildProcesses {
    struct Usage {
        var rssMiB = 0.0, footprintMiB = 0.0, cpuSeconds = 0.0
    }

    private static let ticksToSeconds: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    static func usage(of pid: pid_t) -> Usage? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) == 0
            }
        }
        guard ok else { return nil }
        let mib = 1024.0 * 1024.0
        return Usage(rssMiB: Double(info.ri_resident_size) / mib, footprintMiB: Double(info.ri_phys_footprint) / mib,
                     cpuSeconds: Double(info.ri_user_time + info.ri_system_time) * ticksToSeconds)
    }

    static func ids() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return Array(pids.prefix(Int(bytes)).filter { $0 > 0 })
    }

    /// The exact argv and environment the kernel holds for one of our children, NULs as spaces.
    static func commandLine(of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix(size).map { $0 == 0 ? 0x20 : $0 }, as: UTF8.self)
    }

    /// Children other than the fixture's own RTMP listeners.
    static func publishers() -> [pid_t] {
        ids().filter { pid in commandLine(of: pid).map { !$0.contains(" -listen 1 ") } ?? false }
    }
}

func freeLoopbackPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
        }
    }
    guard ok else { throw POSIXError(.EADDRNOTAVAIL) }
    return UInt16(bigEndian: address.sin_port)
}
