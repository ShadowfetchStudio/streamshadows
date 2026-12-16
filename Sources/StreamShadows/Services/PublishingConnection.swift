import Foundation
import Network

/// A private, single-encoder RTMP connection. The listener is restricted to
/// loopback. Check both ends of the socket against the actual FFmpeg PID before
/// opening an outbound connection. Never send the key back to the child.
final class PublishingConnection: @unchecked Sendable {
    private let endpoint: PublishingEndpoint
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.shadowfetch.streamshadows.ingest", qos: .userInitiated)
    private let lock = NSLock()
    private var outboundPort: UInt16? // lock
    private var failure: String? // lock
    private var client: NWConnection? // queue
    private var server: NWConnection? // queue
    private var filter: RTMPCommandFilter // queue
    private var connected = false // queue
    private var stopped = false // queue
    private let drained = DispatchSemaphore(value: 0)

    var errorMessage: String? { lock.withLock { failure } }

    init(endpoint: PublishingEndpoint, process: Process, arguments: [String]) throws {
        self.endpoint = endpoint
        filter = RTMPCommandFilter(endpoint)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self, weak process] incoming in
            guard let self, let process, !self.stopped, process.isRunning,
                  case let .hostPort(_, source) = incoming.endpoint, let target = self.listener.port,
                  SocketBacklog.queuedBytes(pid: process.processIdentifier, localPort: source.rawValue,
                                            remotePort: target.rawValue) != nil else {
                incoming.cancel()
                return
            }
            self.connect(incoming)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 2) == .success, let port = listener.port else {
            listener.cancel()
            throw RTMPStreamerError.processFailedToStart("Could not open the local connection to FFmpeg.")
        }
        process.arguments = endpoint.localArguments(arguments, port: port.rawValue)
    }

    deinit { listener.cancel() }

    func queuedBytes() -> Int? {
        guard let port = lock.withLock({ outboundPort }) else { return nil }
        return SocketBacklog.queuedBytes(pid: getpid(), localPort: port, remotePort: endpoint.port)
    }

    private func connect(_ incoming: NWConnection) {
        // Some authenticated servers request a fresh socket after a challenge.
        close()
        connected = false
        filter = RTMPCommandFilter(endpoint)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: endpoint.encrypted ? NWProtocolTLS.Options() : nil, tcp: tcp)
        let remote = NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!,
                                  using: params)
        client = incoming
        server = remote
        lock.withLock { failure = nil }
        remote.stateUpdateHandler = { [weak self, weak remote] state in
            guard let self, let remote, remote === self.server, let local = self.client else { return }
            switch state {
            case .ready:
                self.connected = true
                if case let .hostPort(_, port) = remote.currentPath?.localEndpoint {
                    self.lock.withLock { self.outboundPort = port.rawValue }
                }
                self.pump(from: local, to: remote, publishing: true)
                self.pump(from: remote, to: local, publishing: false)
            case .failed(let error), .waiting(let error):
                self.fail(Self.failureMessage(for: error, wasConnected: self.connected))
            default: break
            }
        }
        incoming.start(queue: queue)
        remote.start(queue: queue)
    }

    // At most one 32 KiB send in flight in either direction. Completion on the
    // same serial queue provides backpressure without buffering a second stream.
    private func pump(from input: NWConnection, to output: NWConnection, publishing: Bool) {
        input.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, eof, error in
            guard let self, input === (publishing ? self.client : self.server) else { return }
            do {
                let bytes = try publishing ? self.filter.feed(data ?? Data()) : (data ?? Data())
                guard !bytes.isEmpty else {
                    if eof || error != nil { self.close() }
                    else { self.pump(from: input, to: output, publishing: publishing) }
                    return
                }
                output.send(content: bytes, completion: .contentProcessed { [weak self] sendError in
                    guard let self, input === (publishing ? self.client : self.server) else { return }
                    guard sendError == nil, error == nil, !eof else { self.close(); return }
                    self.pump(from: input, to: output, publishing: publishing)
                })
            } catch {
                self.fail("FFmpeg sent an unsupported RTMP command. Check the FFmpeg version and server settings.")
            }
        }
    }

    static func failureMessage(for error: NWError, wasConnected: Bool) -> String {
        if case .tls = error {
            return "Could not verify the secure connection to the ingest server. Check its host and certificate."
        }
        if wasConnected {
            return "Lost connection to the ingest server. Check your network connection."
        }
        return "Could not connect to the ingest server. Check the server address, port and network connection."
    }

    private func fail(_ message: String) {
        lock.withLock { failure = message }
        close()
    }

    private func close() {
        client?.cancel()
        server?.cancel()
        client = nil
        server = nil
        lock.withLock { outboundPort = nil }
        if stopped { drained.signal() }
    }

    /// Called off the main thread when the child exits. Let the last packets
    /// reach the server, then cancel even if the remote end has stopped reading.
    func finish() {
        listener.cancel()
        queue.async {
            self.stopped = true
            if self.client == nil { self.drained.signal() }
        }
        if drained.wait(timeout: .now() + 0.75) == .timedOut { queue.async { self.close() } }
    }
}
