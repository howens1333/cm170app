import Foundation

public struct HTTPRequest: Equatable {
    public let method: String
    public let path: String
    public let query: [String: String]
    /// Header names are lower-cased.
    public let headers: [String: String]
}

public struct HTTPResponse {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Data

    static let reasons = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                          408: "Request Timeout", 431: "Request Header Fields Too Large", 500: "Internal Server Error",
                          503: "Service Unavailable"]

    public init(status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    public static func json(_ data: Data, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: data)
    }

    public static func html(_ text: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [
            ("Content-Type", "text/html; charset=utf-8"),
            // Self-contained page: no remote content of any kind, connections only back to this server.
            ("Content-Security-Policy",
             "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors *"),
        ], body: Data(text.utf8))
    }

    public static func error(_ status: Int, _ message: String, extra: [(String, String)] = []) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: ["error": message], options: [])) ?? Data()
        var r = HTTPResponse.json(body, status: status)
        r.headers.append(contentsOf: extra)
        return r
    }

    func serialized(includeBody: Bool) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        var all = headers
        all.append(("Content-Length", String(body.count)))
        all.append(("Cache-Control", "no-store"))
        all.append(("X-Content-Type-Options", "nosniff"))
        all.append(("Referrer-Policy", "no-referrer"))
        all.append(("Connection", "close"))
        for (k, v) in all { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        if includeBody { out.append(body) }
        return out
    }
}

/// Writes Server-Sent Events to one connected client. Safe to call from any thread.
public final class EventStreamWriter {
    private let write: (Data) -> Void
    private let closer: () -> Void
    init(write: @escaping (Data) -> Void, close: @escaping () -> Void) { self.write = write; self.closer = close }

    public func send(event: String? = nil, data: String) {
        var text = ""
        if let event = event { text += "event: \(event)\n" }
        for line in data.split(separator: "\n", omittingEmptySubsequences: false) { text += "data: \(line)\n" }
        text += "\n"
        write(Data(text.utf8))
    }

    public func close() { closer() }
}

public struct EventStreamHandler {
    public let onOpen: (EventStreamWriter) -> Void
    public let onClose: () -> Void
    public init(onOpen: @escaping (EventStreamWriter) -> Void, onClose: @escaping () -> Void) {
        self.onOpen = onOpen; self.onClose = onClose
    }
}

public enum HTTPResult {
    case response(HTTPResponse)
    case eventStream(EventStreamHandler)
}

public enum HTTPParseResult {
    case incomplete
    case request(HTTPRequest)
    case failure(HTTPResponse)
}

public enum HTTPParser {
    public static let maxHeaderBytes = 16 * 1024
    static let maxTargetLength = 2048
    static let maxHeaders = 64
    static let maxQueryItems = 20

    public static func parse(_ data: Data) -> HTTPParseResult {
        let terminator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: terminator) else {
            return data.count > maxHeaderBytes ? .failure(.error(431, "request headers too large")) : .incomplete
        }
        guard end.lowerBound <= maxHeaderBytes else { return .failure(.error(431, "request headers too large")) }
        let headBytes = data[data.startIndex..<end.lowerBound]
        guard headBytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F || $0 == 0x0D || $0 == 0x0A || $0 == 0x09 }) else {
            return .failure(.error(400, "invalid characters in request"))
        }
        let lines = String(decoding: headBytes, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else {
            return .failure(.error(400, "malformed request line"))
        }
        let method = parts[0], target = parts[1]
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isUppercase }) else {
            return .failure(.error(400, "malformed method"))
        }
        guard method == "GET" || method == "HEAD" else {
            return .failure(.error(405, "method not allowed", extra: [("Allow", "GET, HEAD")]))
        }
        guard target.hasPrefix("/"), target.count <= maxTargetLength, !target.contains("#") else {
            return .failure(.error(400, "invalid request target"))
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else {
                return .failure(.error(400, "malformed header"))
            }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers.count > maxHeaders { return .failure(.error(431, "too many headers")) }
        }
        if let cl = headers["content-length"], cl != "0" { return .failure(.error(400, "request bodies are not supported")) }
        if headers["transfer-encoding"] != nil { return .failure(.error(400, "request bodies are not supported")) }

        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            for item in target[target.index(after: q)...].split(separator: "&").prefix(maxQueryItems) {
                let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(kv[0]).removingPercentEncoding ?? ""
                if !key.isEmpty { query[key] = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? "") : "" }
            }
        }
        return .request(HTTPRequest(method: method, path: path, query: query, headers: headers))
    }

    /// Host-header check that blocks DNS-rebinding attacks while the server is loopback-only.
    public static func isLoopbackHost(_ hostHeader: String) -> Bool {
        var host = hostHeader.lowercased()
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            host = String(host[host.index(after: host.startIndex)..<close])
        } else if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

/// Exact-path routes. Other integrations can register more via `LocalServer.router`.
public final class HTTPRouter {
    private var routes: [String: (HTTPRequest) -> HTTPResult] = [:]
    private let lock = NSLock()
    public init() {}

    public func get(_ path: String, _ handler: @escaping (HTTPRequest) -> HTTPResult) {
        lock.lock(); routes[path] = handler; lock.unlock()
    }

    public func handle(_ request: HTTPRequest) -> HTTPResult {
        lock.lock(); let handler = routes[request.path]; lock.unlock()
        return handler?(request) ?? .response(.error(404, "not found"))
    }
}
