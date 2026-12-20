import Darwin
import Foundation
import XCTest
@testable import SessionOrb

final class LocalEventServerTests: XCTestCase {
    func testLoopbackHTTPBoundariesAndSplitUTF8() throws {
        let ready = expectation(description: "Listening on loopback")
        let event = expectation(description: "Exactly one valid event")
        event.assertForOverFulfill = true
        var port: UInt16 = 0
        let server = LocalEventServer(port: 0) { payload in
            XCTAssertEqual(payload.sessionSource, .deepseekHarness)
            XCTAssertEqual(payload.title, "你好")
            event.fulfill()
        }
        defer { server.stop() }
        server.start { port = $0; ready.fulfill() }
        wait(for: [ready], timeout: 3)
        guard port > 0 else { return XCTFail("No listener port") }

        func request(_ parts: [Data]) throws -> String {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EBADF) }
            defer { close(fd) }
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
            for (index, part) in parts.enumerated() {
                if index > 0 { usleep(25_000) }
                let sent = part.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, part.count, 0) }
                XCTAssertEqual(sent, part.count)
            }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let received = recv(fd, &buffer, buffer.count, 0)
            guard received > 0 else { throw POSIXError(.ETIMEDOUT) }
            return String(decoding: buffer.prefix(received), as: UTF8.self)
        }
        for (path, code) in [("/health", 200), ("/health-extra", 404), ("/debug", 404)] {
            let response = try request([Data("GET \(path) HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8)])
            XCTAssertTrue(response.hasPrefix("HTTP/1.1 \(code)"), response)
        }
        let json = #"{"title":"你好","source":"deepseek_harness","sessionId":"s1","status":"running"}"#
        let header = Data("POST /v1/event HTTP/1.1\r\nContent-Length: \(json.utf8.count)\r\n\r\n".utf8)
        let body = Data(json.utf8)
        let split = try XCTUnwrap(body.firstIndex(of: 0xe4)) + 1
        let ok = try request([header.prefix(7), header.dropFirst(7), body.prefix(split), body.dropFirst(split)])
        XCTAssertTrue(ok.contains(#"{"accepted":true}"#))
        wait(for: [event], timeout: 1)
        let invalid = json.replacingOccurrences(of: "running", with: "invalid")
        XCTAssertTrue(try request([header + Data(invalid.utf8)]).hasPrefix("HTTP/1.1 400"))
        let big = "POST /event HTTP/1.1\r\nContent-Length: 999999\r\n\r\n"
        XCTAssertTrue(try request([Data(big.utf8)]).hasPrefix("HTTP/1.1 413"))
    }
}
