import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SocketServerError: Error, Equatable {
    case portInUse(UInt16)
    case failed(String)

    var message: String {
        switch self {
        case .portInUse(let p): return "Port \(p) is already in use by another program. Choose a different port."
        case .failed(let m): return m
        }
    }
}

/// A small non-blocking HTTP/1.1 server on BSD sockets + GCD. One serial queue does all the work, so it
/// uses a single thread's worth of CPU and never blocks the caller. Every response closes the connection,
/// except event streams, which stay open until the client leaves.
final class SocketServer {
    private let queue = DispatchQueue(label: "cm170.http")
    private var listeners: [(fd: Int32, source: DispatchSourceRead)] = []
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var timer: DispatchSourceTimer?
    private let listenerGroup = DispatchGroup()     // lets stop() wait until the OS has really closed the listeners

    var handler: (HTTPRequest) -> HTTPResult = { _ in .response(.error(404, "not found")) }
    /// Called about once a second on the server queue (freshness checks).
    var onTick: (() -> Void)?

    var maxConnections = 64
    var maxStreams = 16
    var requestTimeout: TimeInterval = 10
    var pingInterval: TimeInterval = 10

    private(set) var port: UInt16 = 0
    var connectionCount: Int { queue.sync { connections.count } }

    // MARK: Lifecycle

    func start(port requested: UInt16, allowNetwork: Bool) throws {
        try queue.sync {
            var chosen = requested
            var fds: [Int32] = []
            do {
                let v4 = try makeListener(family: AF_INET, port: chosen, allowNetwork: allowNetwork)
                chosen = v4.port
                fds.append(v4.fd)
                // ::1 too, so "localhost" works whichever address a client resolves first. Optional.
                if let v6 = try? makeListener(family: AF_INET6, port: chosen, allowNetwork: allowNetwork) {
                    fds.append(v6.fd)
                }
            } catch {
                fds.forEach { close($0) }
                throw error
            }
            port = chosen
            for fd in fds {
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self] in self?.acceptAll(on: fd) }
                listenerGroup.enter()
                let group = listenerGroup
                source.setCancelHandler { close(fd); group.leave() }
                source.resume()
                listeners.append((fd, source))
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        defer { _ = listenerGroup.wait(timeout: .now() + 2) }     // outside the queue: cancel handlers run on it
        queue.sync {
            timer?.cancel(); timer = nil
            for l in listeners { l.source.cancel() }
            listeners.removeAll()
            for c in Array(connections.values) { c.close() }
            connections.removeAll()
        }
    }

    private func makeListener(family: Int32, port: UInt16, allowNetwork: Bool) throws -> (fd: Int32, port: UInt16) {
        let fd = socket(family, streamSocketType, 0)
        guard fd >= 0 else { throw SocketServerError.failed("Could not create a socket (\(String(cString: strerror(errno))))") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif

        var rc: Int32
        if family == AF_INET {
            var addr = sockaddr_in()
            #if canImport(Darwin)
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            inet_pton(AF_INET, allowNetwork ? "0.0.0.0" : "127.0.0.1", &addr.sin_addr)
            rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        } else {
            setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            #if canImport(Darwin)
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            inet_pton(AF_INET6, allowNetwork ? "::" : "::1", &addr.sin6_addr)
            rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
        }
        guard rc == 0 else {
            let code = errno
            close(fd)
            if code == EADDRINUSE { throw SocketServerError.portInUse(port) }
            throw SocketServerError.failed("Could not listen on port \(port): \(String(cString: strerror(code)))")
        }
        guard listen(fd, 64) == 0 else {
            let code = errno; close(fd)
            throw SocketServerError.failed("Could not listen: \(String(cString: strerror(code)))")
        }
        setNonBlocking(fd)

        var bound = port
        if port == 0 {
            var storage = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) }
            }
            bound = withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        return (fd, bound)
    }

    // MARK: Accepting + housekeeping (server queue)

    private func acceptAll(on listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }                 // EAGAIN: nothing more to accept
            if connections.count >= maxConnections { close(fd); continue }
            setNonBlocking(fd)
            var yes: Int32 = 1
            #if canImport(Darwin)
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            #endif
            setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            let c = Connection(fd: fd, server: self, queue: queue)
            connections[ObjectIdentifier(c)] = c
            c.activate()
        }
    }

    private func tick() {
        let now = Date()
        for c in Array(connections.values) { c.housekeeping(now: now) }
        onTick?()
    }

    fileprivate func remove(_ c: Connection) { connections[ObjectIdentifier(c)] = nil }
    fileprivate var streamCount: Int { connections.values.filter { $0.isStreaming }.count }
}

#if canImport(Darwin)
private let streamSocketType: Int32 = SOCK_STREAM
#else
private let streamSocketType = Int32(SOCK_STREAM.rawValue)
#endif

private func closeDescriptor(_ fd: Int32) { _ = close(fd) }

private func rawSend(_ fd: Int32, _ data: UnsafeRawPointer?, _ count: Int) -> Int {
    #if canImport(Darwin)
    return send(fd, data, count, 0)
    #else
    return send(fd, data, count, Int32(MSG_NOSIGNAL))
    #endif
}

private func setNonBlocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
}

private final class Connection {
    let fd: Int32
    unowned let server: SocketServer
    let queue: DispatchQueue
    var readSource: DispatchSourceRead?
    var writeSource: DispatchSourceWrite?
    var inbuf = Data()
    var outbuf = Data()
    var closed = false
    var closeAfterFlush = false
    var isStreaming = false
    var streamHandler: EventStreamHandler?
    var headRequest = false
    let createdAt = Date()
    var lastPing = Date()

    init(fd: Int32, server: SocketServer, queue: DispatchQueue) {
        self.fd = fd; self.server = server; self.queue = queue
    }

    func activate() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readable() }
        source.setCancelHandler { [fd] in closeDescriptor(fd) }
        readSource = source
        source.resume()
    }

    func housekeeping(now: Date) {
        if closed { return }
        if !isStreaming && !closeAfterFlush && now.timeIntervalSince(createdAt) > server.requestTimeout {
            close()      // slow or idle client that never finished its request
        } else if isStreaming && now.timeIntervalSince(lastPing) >= server.pingInterval {
            lastPing = now
            writer.send(event: "ping", data: "1")
        }
    }

    // MARK: Reading

    private func readable() {
        if closed { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                if isStreaming || closeAfterFlush { continue }      // ignore anything after the request
                inbuf.append(contentsOf: buffer[0..<n])
                process()
                if closed { return }
            } else if n == 0 {
                close(); return                                     // client hung up
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                if errno == EINTR { continue }
                close(); return
            }
        }
    }

    private func process() {
        switch HTTPParser.parse(inbuf) {
        case .incomplete:
            return
        case .failure(let response):
            respond(response, includeBody: true)
        case .request(let request):
            headRequest = request.method == "HEAD"
            switch server.handler(request) {
            case .response(let r):
                respond(r, includeBody: !headRequest)
            case .eventStream(let handler):
                if headRequest || server.streamCount >= server.maxStreams {
                    respond(.error(503, "too many open streams"), includeBody: true)
                } else {
                    startStream(handler)
                }
            }
        }
        inbuf.removeAll()
    }

    private func respond(_ response: HTTPResponse, includeBody: Bool) {
        closeAfterFlush = true
        send(response.serialized(includeBody: includeBody))
    }

    // MARK: Streaming

    lazy var writer: EventStreamWriter = EventStreamWriter(
        write: { [weak self] data in self?.queue.async { self?.send(data) } },
        close: { [weak self] in self?.queue.async { self?.close() } })

    private func startStream(_ handler: EventStreamHandler) {
        isStreaming = true
        streamHandler = handler
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nCache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\nX-Accel-Buffering: no\r\nConnection: close\r\n\r\nretry: 2000\n\n"
        send(Data(head.utf8))
        handler.onOpen(writer)
    }

    // MARK: Writing

    func send(_ data: Data) {
        if closed { return }
        outbuf.append(data)
        if outbuf.count > 256 * 1024 { close(); return }          // a stalled client must not grow memory
        flush()
    }

    private func flush() {
        while !outbuf.isEmpty && !closed {
            let n = outbuf.withUnsafeBytes { rawSend(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                outbuf.removeFirst(n)
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                armWriteSource()
                return
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                close(); return
            }
        }
        if outbuf.isEmpty {
            disarmWriteSource()
            if closeAfterFlush { close() }
        }
    }

    private func armWriteSource() {
        guard writeSource == nil else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.flush() }
        writeSource = source
        source.resume()
    }

    private func disarmWriteSource() {
        writeSource?.cancel()
        writeSource = nil
    }

    func close() {
        if closed { return }
        closed = true
        disarmWriteSource()
        readSource?.cancel()          // its cancel handler closes the descriptor
        readSource = nil
        server.remove(self)
        if let h = streamHandler { streamHandler = nil; h.onClose() }
    }
}
