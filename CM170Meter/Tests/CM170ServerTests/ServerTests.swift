import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import CM170Server
import CM170Core

// MARK: helpers

func makeReading(_ tenths: Int, flags: UInt8 = 0x18) -> MeterReading {
    var f = [UInt8](repeating: 0, count: 32)
    f[0] = 2; f[31] = 3; f[1] = flags
    f[5] = UInt8(tenths >> 8); f[6] = UInt8(tenths & 0xFF)
    return try! MeterReading(frame: f)
}

#if canImport(Darwin)
private let streamSocketType: Int32 = SOCK_STREAM
#else
private let streamSocketType = Int32(SOCK_STREAM.rawValue)
#endif

private func tcpConnect(port: UInt16, host: String = "127.0.0.1") -> Int32? {
    let fd = socket(AF_INET, streamSocketType, 0)
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    inet_pton(AF_INET, host, &addr.sin_addr)
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    if rc != 0 { close(fd); return nil }
    var tv = timeval(tv_sec: 0, tv_usec: 100_000)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    return fd
}

private func writeAll(_ fd: Int32, _ s: String) { let d = Array(s.utf8); _ = write(fd, d, d.count) }

/// Reads until the server closes the connection or `timeout` passes.
private func readAll(_ fd: Int32, timeout: TimeInterval = 3) -> String {
    var out = Data(); var buf = [UInt8](repeating: 0, count: 8192)
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        let n = read(fd, &buf, buf.count)
        if n > 0 { out.append(contentsOf: buf[0..<n]) } else if n == 0 { break }
    }
    return String(decoding: out, as: UTF8.self)
}

/// Reads until `needle` appears `count` times (or timeout). Returns everything read so far.
private func readUntil(_ fd: Int32, needle: String, count: Int, timeout: TimeInterval = 3) -> String {
    var text = ""; var buf = [UInt8](repeating: 0, count: 8192)
    let end = Date().addingTimeInterval(timeout)
    while Date() < end && text.components(separatedBy: needle).count - 1 < count {
        let n = read(fd, &buf, buf.count)
        if n > 0 { text += String(decoding: buf[0..<n], as: UTF8.self) } else if n == 0 { break }
    }
    return text
}

struct HTTPReply { let status: Int; let headers: String; let body: String
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:] } }

private func request(port: UInt16, _ raw: String) -> HTTPReply? {
    guard let fd = tcpConnect(port: port) else { return nil }
    defer { close(fd) }
    writeAll(fd, raw)
    let text = readAll(fd)
    let parts = text.components(separatedBy: "\r\n\r\n")
    guard let head = parts.first, let first = head.split(separator: " ").dropFirst().first, let status = Int(first) else { return nil }
    return HTTPReply(status: status, headers: head, body: parts.dropFirst().joined(separator: "\r\n\r\n"))
}

private func get(_ port: UInt16, _ path: String, host: String? = nil) -> HTTPReply? {
    request(port: port, "GET \(path) HTTP/1.1\r\nHost: \(host ?? "127.0.0.1:\(port)")\r\n\r\n")
}

private func makeServer(config: LocalServerConfiguration = LocalServerConfiguration(port: 0),
                        hub: LiveDataHub = LiveDataHub()) -> (LocalServer, LiveDataHub, UInt16) {
    let s = LocalServer(hub: hub)
    s.apply(config)
    return (s, hub, s.status.port ?? 0)
}

// MARK: tests

final class HubTests: XCTestCase {
    func testNothingIsFabricatedBeforeAnyReading() {
        let s = LiveDataHub().snapshot()
        XCTAssertEqual(s.status, .disconnected); XCTAssertFalse(s.connected); XCTAssertFalse(s.available)
        XCTAssertNil(s.decibels); XCTAssertNil(s.lastMeasurementAt)
    }

    func testLiveThenDisconnectedDropsTheNumber() {
        let hub = LiveDataHub()
        hub.update(state: .live(makeReading(724)))
        XCTAssertEqual(hub.snapshot().decibels, 72.4); XCTAssertEqual(hub.snapshot().unit, "dBA")
        hub.update(state: .disconnected)
        XCTAssertNil(hub.snapshot().decibels, "never serve the last value as if it were current")
        XCTAssertNotNil(hub.snapshot().lastMeasurementAt, "but remember when the last one was")
    }

    func testStaleReadingsAreNotServed() {
        var now = Date(timeIntervalSince1970: 1_000)
        let hub = LiveDataHub(clock: { now })
        hub.update(state: .live(makeReading(600)))
        now = now.addingTimeInterval(4); XCTAssertEqual(hub.snapshot().status, .live)
        now = now.addingTimeInterval(2)
        XCTAssertEqual(hub.snapshot().status, .stale); XCTAssertNil(hub.snapshot().decibels)
        hub.update(reading: makeReading(600))                  // a fresh poll with the same value revives it
        XCTAssertEqual(hub.snapshot().status, .live)
    }

    func testRecordingInfoAndFlags() {
        let hub = LiveDataHub()
        hub.update(state: .live(makeReading(1100, flags: 0x80 | 0x08)))
        XCTAssertTrue(hub.snapshot().overRange); XCTAssertEqual(hub.snapshot().weighting, "A")
        XCTAssertFalse(hub.snapshot().recording)
    }

    func testSubscribersOnlyHearAboutRealChanges() {
        let hub = LiveDataHub(); var count = 0
        let token = hub.subscribe { _ in count += 1 }
        hub.update(state: .live(makeReading(600))); XCTAssertEqual(count, 1)
        hub.update(reading: makeReading(600)); hub.update(reading: makeReading(600)); hub.refresh()
        XCTAssertEqual(count, 1, "identical readings don't spam clients")
        hub.update(reading: makeReading(601)); XCTAssertEqual(count, 2)
        hub.unsubscribe(token); hub.update(reading: makeReading(650)); XCTAssertEqual(count, 2)
    }

    func testJSONFormattingIsExactAndPlatformIndependent() {
        let hub = LiveDataHub()
        hub.update(state: .live(makeReading(701)))
        let text = String(decoding: hub.snapshot().jsonData(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"decibels\":70.1,"), text)         // never 70.099999999999994
        hub.update(state: .live(makeReading(1000)))
        XCTAssertTrue(String(decoding: hub.snapshot().jsonData(), as: UTF8.self).contains("\"decibels\":100.0,"))
        XCTAssertTrue(text.hasPrefix("{\"available\":true,") && text.hasSuffix("}"))
    }

    func testJSONShape() throws {
        let hub = LiveDataHub()
        hub.update(state: .live(makeReading(724)))
        let o = try JSONSerialization.jsonObject(with: hub.snapshot().jsonData()) as! [String: Any]
        XCTAssertEqual(o["connected"] as? Bool, true); XCTAssertEqual(o["recording"] as? Bool, false)
        XCTAssertEqual(o["decibels"] as? Double, 72.4)
        XCTAssertTrue((o["timestamp"] as? String ?? "").contains("T"))
        XCTAssertTrue(o["recordingId"] is NSNull)
        hub.update(state: .disconnected)
        let n = try JSONSerialization.jsonObject(with: hub.snapshot().jsonData()) as! [String: Any]
        XCTAssertTrue(n["decibels"] is NSNull); XCTAssertEqual(n["connected"] as? Bool, false)
    }
}

final class ParserTests: XCTestCase {
    private func parse(_ s: String) -> HTTPParseResult { HTTPParser.parse(Data(s.utf8)) }

    func testParsesRequestAndQuery() {
        guard case .request(let r) = parse("GET /display?bg=000000&label=0&x=a%20b HTTP/1.1\r\nHost: localhost:8170\r\nX-Foo:  bar \r\n\r\n") else { return XCTFail() }
        XCTAssertEqual(r.method, "GET"); XCTAssertEqual(r.path, "/display")
        XCTAssertEqual(r.query["bg"], "000000"); XCTAssertEqual(r.query["x"], "a b")
        XCTAssertEqual(r.headers["host"], "localhost:8170"); XCTAssertEqual(r.headers["x-foo"], "bar")
    }

    func testIncompleteAndRejections() {
        if case .incomplete = parse("GET / HTTP/1.1\r\nHost: x\r\n") {} else { XCTFail() }
        func status(_ s: String) -> Int? { if case .failure(let r) = parse(s) { return r.status }; return nil }
        XCTAssertEqual(status("POST / HTTP/1.1\r\n\r\n"), 405)
        XCTAssertEqual(status("GARBAGE\r\n\r\n"), 400)
        XCTAssertEqual(status("GET noslash HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/2.0\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nContent-Length: 5\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nbad header\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /\u{0}x HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET /" + String(repeating: "a", count: 3000) + " HTTP/1.1\r\n\r\n"), 400)
        XCTAssertEqual(status("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 20000)), 431)
    }

    func testLoopbackHostCheck() {
        for ok in ["localhost", "localhost:8170", "127.0.0.1:8170", "[::1]:8170", "LOCALHOST"] { XCTAssertTrue(HTTPParser.isLoopbackHost(ok), ok) }
        for bad in ["evil.com", "evil.com:8170", "127.0.0.1.evil.com", "192.168.1.5:8170", "localhost.evil.com"] { XCTAssertFalse(HTTPParser.isLoopbackHost(bad), bad) }
    }
}

final class ServerEndpointTests: XCTestCase {
    func testCurrentReturnsActualState() throws {
        let (server, hub, port) = makeServer(); defer { server.stop() }
        XCTAssertTrue(server.status.isRunning)

        var r = try XCTUnwrap(get(port, "/api/current"))
        XCTAssertEqual(r.status, 200)
        XCTAssertTrue(r.headers.contains("application/json"))
        XCTAssertEqual(r.json["connected"] as? Bool, false)
        XCTAssertTrue(r.json["decibels"] is NSNull, "no meter, no number")

        hub.update(state: .live(makeReading(724)))
        r = try XCTUnwrap(get(port, "/api/current"))
        XCTAssertEqual(r.json["connected"] as? Bool, true)
        XCTAssertEqual(r.json["decibels"] as? Double, 72.4)
        XCTAssertEqual(r.json["unit"] as? String, "dBA")
        XCTAssertEqual(r.json["recording"] as? Bool, false)

        hub.update(state: .disconnected)
        r = try XCTUnwrap(get(port, "/api/current"))
        XCTAssertTrue(r.json["decibels"] is NSNull); XCTAssertEqual(r.json["status"] as? String, "disconnected")
    }

    func testDisplayIsSelfContainedHTML() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        let r = try XCTUnwrap(get(port, "/display"))
        XCTAssertEqual(r.status, 200); XCTAssertTrue(r.headers.contains("text/html"))
        XCTAssertTrue(r.headers.contains("Content-Security-Policy"))
        XCTAssertTrue(r.body.contains("EventSource")); XCTAssertTrue(r.body.contains("/api/events"))
        XCTAssertTrue(r.body.contains("/api/current"), "polling fallback")
        XCTAssertFalse(r.body.contains("http://") || r.body.contains("https://"), "no external resources")
        XCTAssertFalse(r.body.lowercased().contains("<button") || r.body.lowercased().contains("<a "), "no controls or navigation")
    }

    func testUnknownPathsMethodsAndGarbage() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        XCTAssertEqual(get(port, "/")?.status, 404)
        XCTAssertEqual(get(port, "/api/history")?.status, 404, "no history exposed")
        XCTAssertEqual(get(port, "/api/current/")?.status, 404)
        XCTAssertEqual(request(port: port, "POST /api/current HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")?.status, 405)
        XCTAssertEqual(request(port: port, "DELETE / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")?.status, 405)
        XCTAssertEqual(request(port: port, "this is not http\r\n\r\n")?.status, 400)
        XCTAssertEqual(get(port, "/api/current")?.status, 200, "server still healthy after abuse")
    }

    func testHeadHasNoBody() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        let r = try XCTUnwrap(request(port: port, "HEAD /api/current HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"))
        XCTAssertEqual(r.status, 200); XCTAssertEqual(r.body, ""); XCTAssertTrue(r.headers.contains("Content-Length"))
    }

    func testHostHeaderIsValidatedInLoopbackMode() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        XCTAssertEqual(get(port, "/api/current", host: "localhost:\(port)")?.status, 200)
        XCTAssertEqual(get(port, "/api/current", host: "evil.example.com")?.status, 403, "DNS-rebinding defence")
        XCTAssertEqual(get(port, "/display", host: "192.168.1.9:\(port)")?.status, 403)
    }

    func testNoCORSHeadersSoOtherWebsitesCannotReadIt() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        let r = try XCTUnwrap(get(port, "/api/current"))
        XCTAssertFalse(r.headers.lowercased().contains("access-control-allow-origin"))
    }

    func testHandlesManyRequests() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        for _ in 0..<150 { XCTAssertEqual(get(port, "/api/current")?.status, 200) }
        let end = Date().addingTimeInterval(2)
        while server.openConnectionCount > 0 && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(server.openConnectionCount, 0, "connections are released")
    }

    func testSlowClientsAreDroppedWithoutBlockingOthers() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        server.requestTimeout = 0.6
        let idle = try XCTUnwrap(tcpConnect(port: port)); defer { close(idle) }
        writeAll(idle, "GET /api/cur")                                   // never finishes
        XCTAssertEqual(get(port, "/api/current")?.status, 200, "others are served meanwhile")
        let end = Date().addingTimeInterval(3.5); var closedByServer = false; var b = [UInt8](repeating: 0, count: 16)
        while Date() < end { if read(idle, &b, 16) == 0 { closedByServer = true; break } }
        XCTAssertTrue(closedByServer)
    }

    func testExtensibleRouter() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        server.router.get("/api/ping") { _ in .response(.json(Data("{\"pong\":true}".utf8))) }
        XCTAssertEqual(get(port, "/api/ping")?.json["pong"] as? Bool, true)
    }
}

final class ServerStreamTests: XCTestCase {
    func testStreamSendsCurrentStateThenUpdatesAndCleansUp() throws {
        let (server, hub, port) = makeServer(); defer { server.stop() }
        let fd = try XCTUnwrap(tcpConnect(port: port)); defer { close(fd) }
        writeAll(fd, "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAccept: text/event-stream\r\n\r\n")
        var text = readUntil(fd, needle: "event: reading", count: 1)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200"), text)
        XCTAssertTrue(text.contains("text/event-stream"))
        XCTAssertTrue(text.contains("\"decibels\":null"), "initial state is honest: no meter")
        XCTAssertEqual(hub.subscriberCount, 1)

        hub.update(state: .live(makeReading(655)))
        text += readUntil(fd, needle: "event: reading", count: 1)
        XCTAssertTrue(text.contains("\"decibels\":65.5"), text)

        hub.update(reading: makeReading(655))                             // no change, no event
        hub.update(reading: makeReading(701))
        text += readUntil(fd, needle: "70.1", count: 1)
        XCTAssertTrue(text.contains("\"decibels\":70.1"))
        XCTAssertEqual(text.components(separatedBy: "\"decibels\":65.5").count - 1, 1, "65.5 sent exactly once")

        close(fd)
        let end = Date().addingTimeInterval(3)
        while hub.subscriberCount > 0 && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(hub.subscriberCount, 0, "subscription is removed when the client leaves")
    }

    func testStreamSendsKeepAlivePings() throws {
        let hub = LiveDataHub(); let server = LocalServer(hub: hub); server.pingInterval = 1
        server.apply(LocalServerConfiguration(port: 0)); defer { server.stop() }
        let fd = try XCTUnwrap(tcpConnect(port: server.status.port!)); defer { close(fd) }
        writeAll(fd, "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        let text = readUntil(fd, needle: "event: ping", count: 1, timeout: 4)
        XCTAssertTrue(text.contains("event: ping"), text)
    }

    func testStaleReadingsPushedToStreamsWithoutNewData() throws {
        var now = Date(timeIntervalSince1970: 5_000)
        let lock = NSLock()
        let hub = LiveDataHub(clock: { lock.lock(); defer { lock.unlock() }; return now })
        let server = LocalServer(hub: hub); server.apply(LocalServerConfiguration(port: 0)); defer { server.stop() }
        hub.update(state: .live(makeReading(600)))
        let fd = try XCTUnwrap(tcpConnect(port: server.status.port!)); defer { close(fd) }
        writeAll(fd, "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        var text = readUntil(fd, needle: "event: reading", count: 1)
        XCTAssertTrue(text.contains("\"decibels\":60"))
        lock.lock(); now = now.addingTimeInterval(10); lock.unlock()      // meter silently stops delivering
        text += readUntil(fd, needle: "\"status\":\"stale\"", count: 1, timeout: 4)
        XCTAssertTrue(text.contains("\"status\":\"stale\""), "server's 1 s tick tells clients the data went stale")
    }

    func testStreamLimit() throws {
        let (server, _, port) = makeServer(); defer { server.stop() }
        var fds: [Int32] = []; defer { fds.forEach { close($0) } }
        for _ in 0..<16 {
            let fd = try XCTUnwrap(tcpConnect(port: port)); fds.append(fd)
            writeAll(fd, "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            XCTAssertTrue(readUntil(fd, needle: "event: reading", count: 1).contains("200"))
        }
        let extra = try XCTUnwrap(request(port: port, "GET /api/events HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"))
        XCTAssertEqual(extra.status, 503)
        XCTAssertEqual(get(port, "/api/current")?.status, 200, "normal requests unaffected by open streams")
    }
}

final class ServerLifecycleTests: XCTestCase {
    func testPortInUseFailsGracefully() throws {
        let (first, _, port) = makeServer(); defer { first.stop() }
        let second = LocalServer(hub: LiveDataHub())
        second.apply(LocalServerConfiguration(port: port))
        guard case .failed(let message) = second.status.state else { return XCTFail("expected failure") }
        XCTAssertTrue(message.contains("already in use"), message)
        XCTAssertNil(second.status.displayURL)
        XCTAssertEqual(get(port, "/api/current")?.status, 200, "first server unaffected")
    }

    func testStopClosesThePortAndCanRestart() throws {
        let (server, _, port) = makeServer()
        server.stop()
        XCTAssertNil(tcpConnect(port: port), "nothing listens after stop")
        XCTAssertEqual(server.status.state, .disabled)
        server.restart(LocalServerConfiguration(port: port))
        XCTAssertTrue(server.status.isRunning); XCTAssertEqual(get(port, "/api/current")?.status, 200)
        server.stop()
    }

    func testDisabledAndInvalidConfigurations() {
        let s = LocalServer(hub: LiveDataHub())
        s.apply(LocalServerConfiguration(enabled: false, port: 8170))
        XCTAssertEqual(s.status.state, .disabled)
        s.apply(LocalServerConfiguration(enabled: true, port: 80))
        if case .failed = s.status.state {} else { XCTFail("privileged port must be refused") }
    }

    func testReapplyingSameConfigurationKeepsTheServer() throws {
        let server = LocalServer(hub: LiveDataHub())
        server.apply(LocalServerConfiguration(port: 0)); let p = server.status.port
        server.apply(LocalServerConfiguration(port: 0))
        XCTAssertEqual(server.status.port, p); server.stop()
    }

    func testStatusURLs() {
        let s = LocalServerStatus(state: .running, port: 8170, allowNetwork: false)
        XCTAssertEqual(s.displayURL, "http://127.0.0.1:8170/display")
        XCTAssertEqual(s.apiURL, "http://127.0.0.1:8170/api/current")
        XCTAssertTrue(s.networkDisplayURLs.isEmpty)
    }

    func testBindsToLocalhostOnlyByDefault() throws {
        guard let lan = NetworkAddresses.lanIPv4().first else { throw XCTSkip("no non-loopback address on this machine") }
        let (server, _, port) = makeServer(); defer { server.stop() }
        XCTAssertNotNil(tcpConnect(port: port, host: "127.0.0.1"))
        XCTAssertNil(tcpConnect(port: port, host: lan), "must not be reachable from the network by default")
    }

    func testNetworkAccessIsOptInAndHostCheckRelaxes() throws {
        guard let lan = NetworkAddresses.lanIPv4().first else { throw XCTSkip("no non-loopback address on this machine") }
        let (server, _, port) = makeServer(config: LocalServerConfiguration(port: 0, allowNetwork: true)); defer { server.stop() }
        let fd = try XCTUnwrap(tcpConnect(port: port, host: lan)); defer { close(fd) }
        writeAll(fd, "GET /api/current HTTP/1.1\r\nHost: \(lan):\(port)\r\n\r\n")
        XCTAssertTrue(readAll(fd).hasPrefix("HTTP/1.1 200"))
        XCTAssertFalse(server.status.networkDisplayURLs.isEmpty)
    }
}
