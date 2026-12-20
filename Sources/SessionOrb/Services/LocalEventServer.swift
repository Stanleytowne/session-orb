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

    public func start() {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        do {
            let newListener = try NWListener(using: params)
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
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            if request.hasPrefix("GET /health") {
                self.sendResponse(connection, status: "200 OK", body: "{\"ok\":true}")
                return
            }

            if request.hasPrefix("GET /debug"), let onDebug = self.onDebug {
                self.sendResponse(connection, status: "200 OK", body: onDebug())
                return
            }

            if request.hasPrefix("POST /v1/event") || request.hasPrefix("POST /event") {
                if let bodyRange = request.range(of: "\r\n\r\n") ?? request.range(of: "\n\n") {
                    let bodyStr = String(request[bodyRange.upperBound...])
                    if let bodyData = bodyStr.data(using: .utf8),
                       let payload = try? JSONDecoder().decode(WebhookEventPayload.self, from: bodyData) {
                        self.onEvent(payload)
                        self.sendResponse(connection, status: "200 OK", body: "{\"accepted\":true}")
                        return
                    }
                }
                self.sendResponse(connection, status: "400 Bad Request", body: "{\"error\":\"invalid_json\"}")
                return
            }

            self.sendResponse(connection, status: "404 Not Found", body: "{\"error\":\"not_found\"}")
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
