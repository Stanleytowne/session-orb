import Foundation
import Network

/// Ultra-lightweight localhost HTTP server (127.0.0.1:47821) built on Network.framework.
/// Receives real-time lifecycle webhook events from Antigravity hooks.json, DSH plugins, or scripts.
public final class LocalEventServer {
    public static let defaultPort: UInt16 = 47821

    private let port: UInt16
    private let queue = DispatchQueue(label: "com.sessionorb.http", qos: .utility)
    private var listener: NWListener?
    private let onEvent: (WebhookEventPayload) -> Void
    private let onDebug: (() -> String)?

    public init(
        port: UInt16 = LocalEventServer.defaultPort,
        onEvent: @escaping (WebhookEventPayload) -> Void,
        onDebug: (() -> String)? = nil
    ) {
        self.port = port
        self.onEvent = onEvent
        self.onDebug = onDebug
    }

    public func start(onReady: ((UInt16) -> Void)? = nil) {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let newListener = try NWListener(using: params)
            newListener.stateUpdateHandler = { [weak newListener] state in
                if case .ready = state, let port = newListener?.port { onReady?(port.rawValue) }
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            // Port may already be in use if another instance is running; fail gracefully
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { [weak connection] in connection?.cancel() }
        receive(connection, buffer: Data())
    }

    /// TCP may split a header, a JSON value or a UTF-8 scalar across packets.
    /// Hooks send one length-delimited request per connection.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, eof, error in
            guard let self, error == nil, let data, !data.isEmpty else {
                connection.cancel()
                return
            }
            let request = buffer + data
            func reject(_ code: String = "400 Bad Request") {
                self.sendResponse(connection, status: code, body: #"{"error":"invalid_request"}"#)
            }
            func needMore() {
                if eof { reject() } else { self.receive(connection, buffer: request) }
            }
            guard request.count <= 65_536 else { reject("413 Payload Too Large"); return }
            guard let boundary = request.range(of: Data("\r\n\r\n".utf8)) ?? request.range(of: Data("\n\n".utf8)) else {
                if request.count > 8192 { reject() } else { needMore() }
                return
            }
            guard boundary.lowerBound <= 8192,
                  let header = String(data: request[..<boundary.lowerBound], encoding: .utf8) else {
                reject()
                return
            }
            let lines = header.components(separatedBy: .newlines).filter { !$0.isEmpty }
            guard let parts = lines.first?.split(separator: " "), parts.count == 3 else { reject(); return }
            switch (parts[0], parts[1]) {
            case ("GET", "/health"):
                self.sendResponse(connection, status: "200 OK", body: #"{"ok":true}"#)
            case ("GET", "/debug") where self.onDebug != nil:
                self.sendResponse(connection, status: "200 OK", body: self.onDebug?() ?? "{}")
            case ("POST", "/v1/event"), ("POST", "/event"):
                var length: Int?
                for line in lines.dropFirst() {
                    let pair = line.split(separator: ":", maxSplits: 1)
                    guard pair.count == 2 else { reject(); return }
                    switch pair[0].lowercased() {
                    case "content-length":
                        guard length == nil, let n = Int(pair[1].trimmingCharacters(in: .whitespaces)), n > 0 else {
                            reject(); return
                        }
                        length = n
                    case "transfer-encoding": reject(); return
                    default: continue
                    }
                }
                guard let length else { reject("411 Length Required"); return }
                guard length <= 65_536 - boundary.upperBound else { reject("413 Payload Too Large"); return }
                let bytes = request[boundary.upperBound...]
                guard bytes.count >= length else { needMore(); return }
                guard bytes.count == length,
                      let payload = try? JSONDecoder().decode(WebhookEventPayload.self, from: bytes),
                      payload.isValid else { reject(); return }
                self.onEvent(payload)
                self.sendResponse(connection, status: "200 OK", body: #"{"accepted":true}"#)
            default:
                self.sendResponse(connection, status: "404 Not Found", body: #"{"error":"not_found"}"#)
            }
        }
    }

    private func sendResponse(_ connection: NWConnection, status: String, body: String) {
        let response = """
        HTTP/1.1 \(status)\r
        Content-Type: application/json\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
