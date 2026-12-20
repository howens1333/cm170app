import Foundation
import CM170Core

public struct LocalServerConfiguration: Equatable {
    public var enabled: Bool
    /// 1024...65535, or 0 for "any free port" (tests).
    public var port: UInt16
    /// false = this Mac only (127.0.0.1 and ::1). true = also reachable from other devices on the network.
    public var allowNetwork: Bool

    public static let defaultPort: UInt16 = 8170
    public init(enabled: Bool = true, port: UInt16 = LocalServerConfiguration.defaultPort, allowNetwork: Bool = false) {
        self.enabled = enabled; self.port = port; self.allowNetwork = allowNetwork
    }

    public var isValid: Bool { port == 0 || port >= 1024 }
}

public struct LocalServerStatus: Equatable {
    public enum State: Equatable { case disabled, running, failed(String) }
    public var state: State
    public var port: UInt16?
    public var allowNetwork: Bool

    public init(state: State, port: UInt16?, allowNetwork: Bool) {
        self.state = state; self.port = port; self.allowNetwork = allowNetwork
    }

    public var isRunning: Bool { state == .running }
    public var displayURL: String? { port.map { "http://127.0.0.1:\($0)/display" } }
    public var apiURL: String? { port.map { "http://127.0.0.1:\($0)/api/current" } }
    /// Addresses for other devices (only when network access is enabled).
    public var networkDisplayURLs: [String] {
        guard isRunning, allowNetwork, let p = port else { return [] }
        return NetworkAddresses.lanIPv4().map { "http://\($0):\(p)/display" }
    }
}

/// The app's built-in local web server. It serves a read-only view of `hub`; it has no USB, recording or
/// database access at all, so it cannot interfere with them. Never throws: failures become status.
public final class LocalServer {
    public let hub: LiveDataHub
    /// Register more routes here for future integrations.
    public let router = HTTPRouter()
    public var onStatusChange: ((LocalServerStatus) -> Void)?

    private let socketServer = SocketServer()
    private let lock = NSLock()
    private var configuration: LocalServerConfiguration?
    private var _status = LocalServerStatus(state: .disabled, port: nil, allowNetwork: false)
    private var loopbackOnly = true

    public init(hub: LiveDataHub) {
        self.hub = hub
        registerRoutes()
        socketServer.handler = { [weak self] request in
            self?.handle(request) ?? .response(.error(503, "server stopped"))
        }
        socketServer.onTick = { [weak hub] in hub?.refresh() }
    }

    /// Number of display pages / API clients currently holding a live event stream open.
    public var connectedDisplays: Int { hub.subscriberCount }

    public var status: LocalServerStatus { lock.lock(); defer { lock.unlock() }; return _status }

    /// Test hooks.
    var requestTimeout: TimeInterval { get { socketServer.requestTimeout } set { socketServer.requestTimeout = newValue } }
    var pingInterval: TimeInterval { get { socketServer.pingInterval } set { socketServer.pingInterval = newValue } }
    var openConnectionCount: Int { socketServer.connectionCount }

    /// Start, stop or restart to match `config`. Safe to call repeatedly.
    public func apply(_ config: LocalServerConfiguration) {
        lock.lock()
        if config == configuration, case .running = _status.state { lock.unlock(); return }
        lock.unlock()
        restart(config)
    }

    /// Try again with the current configuration (e.g. after freeing the port).
    public func restart(_ config: LocalServerConfiguration? = nil) {
        lock.lock(); let target = config ?? configuration ?? LocalServerConfiguration(); lock.unlock()
        socketServer.stop()
        var newStatus: LocalServerStatus
        if !target.enabled {
            newStatus = LocalServerStatus(state: .disabled, port: nil, allowNetwork: target.allowNetwork)
        } else if !target.isValid {
            newStatus = LocalServerStatus(state: .failed("Port must be between 1024 and 65535."), port: nil,
                                          allowNetwork: target.allowNetwork)
        } else {
            do {
                try socketServer.start(port: target.port, allowNetwork: target.allowNetwork)
                newStatus = LocalServerStatus(state: .running, port: socketServer.port, allowNetwork: target.allowNetwork)
            } catch let e as SocketServerError {
                newStatus = LocalServerStatus(state: .failed(e.message), port: nil, allowNetwork: target.allowNetwork)
            } catch {
                newStatus = LocalServerStatus(state: .failed(error.localizedDescription), port: nil,
                                              allowNetwork: target.allowNetwork)
            }
        }
        lock.lock()
        configuration = target
        loopbackOnly = !target.allowNetwork
        _status = newStatus
        lock.unlock()
        onStatusChange?(newStatus)
    }

    public func stop() {
        socketServer.stop()
        lock.lock()
        _status = LocalServerStatus(state: .disabled, port: nil, allowNetwork: _status.allowNetwork)
        let s = _status
        lock.unlock()
        onStatusChange?(s)
    }

    // MARK: Routing

    private func registerRoutes() {
        router.get("/api/current") { [weak self] _ in
            guard let hub = self?.hub else { return .response(.error(503, "unavailable")) }
            return .response(.json(hub.snapshot().jsonData()))
        }
        router.get("/display") { _ in .response(.html(DisplayPage.html)) }
        router.get("/api/events") { [weak self] _ in
            guard let hub = self?.hub else { return .response(.error(503, "unavailable")) }
            var token: Int?
            return .eventStream(EventStreamHandler(
                onOpen: { writer in
                    // Subscribe first, then send the current state, so no change can slip between the two.
                    token = hub.subscribe { snap in writer.send(event: "reading", data: String(decoding: snap.jsonData(), as: UTF8.self)) }
                    writer.send(event: "reading", data: String(decoding: hub.snapshot().jsonData(), as: UTF8.self))
                },
                onClose: { if let t = token { hub.unsubscribe(t) } }))
        }
    }

    private func handle(_ request: HTTPRequest) -> HTTPResult {
        lock.lock(); let loopback = loopbackOnly; lock.unlock()
        // Loopback-only mode: refuse requests whose Host isn't this machine (blocks DNS-rebinding from web pages).
        if loopback, let host = request.headers["host"], !HTTPParser.isLoopbackHost(host) {
            return .response(.error(403, "forbidden host"))
        }
        return router.handle(request)
    }
}
