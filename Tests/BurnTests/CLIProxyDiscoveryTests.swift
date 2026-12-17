import Foundation
import Testing
@testable import Burn

struct CLIProxyDiscoveryTests {
    @Test func endpointAcceptsLoopbackOnly() {
        #expect(CLIProxyEndpoint(string: "8317") == .standard)
        #expect(CLIProxyEndpoint(string: "localhost:8317") == .standard)
        #expect(CLIProxyEndpoint(string: "http://127.0.0.1:8317/") == .standard)
        #expect(CLIProxyEndpoint(string: "127.0.0.1") == .standard)
        #expect(CLIProxyEndpoint(string: "[::1]:9000")?.host == .ipv6)
        #expect(CLIProxyEndpoint(string: "http://[::1]:9000")?.port == 9000)

        for bad in ["", "0", "70000", "example.com:8317", "192.168.1.10:8317", "https://127.0.0.1:8317",
                    "http://user:pw@127.0.0.1:8317", "http://127.0.0.1:8317/v0", "http://127.0.0.1:8317?x=1",
                    "127.0.0.2:8317", "http://localhost.evil.com:8317", "ftp://127.0.0.1:8317"] {
            #expect(CLIProxyEndpoint(string: bad) == nil, "accepted \(bad)")
        }
    }

    @Test func urlsStayOnLoopbackAndEncodeQueries() {
        let url = CLIProxyEndpoint.standard.url("/v8/management/credentials", query: [("name", "a+b&c=d/é.json")])
        #expect(url.absoluteString == "http://127.0.0.1:8317/v8/management/credentials?name=a%2Bb%26c%3Dd%2F%C3%A9.json")
        #expect(CLIProxyEndpoint(host: .ipv6, port: 8317)!.url("/healthz").absoluteString == "http://[::1]:8317/healthz")
        #expect(CLIProxyEndpoint.isLoopback(URL(string: "http://127.0.0.1:1/x")!))
        #expect(CLIProxyEndpoint.isLoopback(URL(string: "http://[::1]:1/x")!))
        #expect(!CLIProxyEndpoint.isLoopback(URL(string: "https://127.0.0.1:1/x")!))
        #expect(!CLIProxyEndpoint.isLoopback(URL(string: "http://localhost:1/x")!))
        #expect(!CLIProxyEndpoint.isLoopback(URL(string: "http://10.0.0.1:1/x")!))
    }

    @Test func configHintReadsV8AndLegacyLayouts() {
        let v8 = """
        config-version: 8
        server:
          # Server port
          host: ""
          port: 9001 # custom
          tls:
            enable: false
            cert: ""
        access:
          api-keys:
            - "sk-should-never-be-read"
        """
        #expect(CLIProxyConfigHint.parse(v8) == CLIProxyConfigHint(port: 9001, tlsEnabled: false))

        let legacy = """
        port: 8400
        tls:
          enable: true
        remote-management:
          secret-key: "$2a$10$hash"
        """
        #expect(CLIProxyConfigHint.parse(legacy) == CLIProxyConfigHint(port: 8400, tlsEnabled: true))

        let both = "port: 1111\nserver:\n  port: '2222'\n"
        #expect(CLIProxyConfigHint.parse(both).port == 2222)

        #expect(CLIProxyConfigHint.parse("upstream:\n  port: 5555\n").port == nil)
        #expect(CLIProxyConfigHint.parse("server:\n  port: 99999\n").port == nil)
        #expect(CLIProxyConfigHint.parse("server:\n  port: 8317\n---\nport: 1\n").port == 8317)
    }

    @Test func configHintReadsFileFixture() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("burn-cliproxy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.yaml")
        try "server:\n  port: 8555\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(CLIProxyConfigHint.read(paths: [dir.appendingPathComponent("missing").path, file.path])?.port == 8555)
        #expect(CLIProxyConfigHint.read(paths: [dir.appendingPathComponent("missing").path]) == nil)
    }

    @Test func candidatesPreferConfiguredPort() {
        let list = CLIProxyDiscovery.candidates(hint: CLIProxyConfigHint(port: 9001))
        #expect(list.map(\.description) == ["127.0.0.1:9001", "[::1]:9001", "127.0.0.1:8317", "[::1]:8317"])
        #expect(CLIProxyDiscovery.candidates(hint: nil).count == 2)
    }

    @Test func probeUsesPublicRoutesWithoutKey() async throws {
        let fake = FakeCLIProxyTransport()
        fake.on("GET /healthz", .init(body: ["status": "ok"]))
        fake.on("GET /", .init(body: ["message": "CLI Proxy API Server", "endpoints": ["GET /v1/models"]]))
        let found = await CLIProxyDiscovery.discover(hint: CLIProxyConfigHint(port: 8317), transport: fake)
        #expect(found?.endpoint == .standard)
        #expect(fake.requests.map(\.url.path) == ["/healthz", "/"])
        #expect(fake.requests.allSatisfy { $0.headers.isEmpty })
    }

    @Test func probeRejectsOtherServers() async {
        let fake = FakeCLIProxyTransport()
        fake.on("GET /healthz", .init(body: ["status": "ok"]))
        fake.on("GET /", .init(body: ["message": "Some other server"]))
        await #expect(throws: CLIProxyError.notCLIProxy) {
            try await CLIProxyDiscovery.probe(.standard, transport: fake)
        }
        #expect(await CLIProxyDiscovery.discover(hint: nil, transport: fake) == nil)
        #expect(await CLIProxyDiscovery.discover(hint: CLIProxyConfigHint(port: 8317, tlsEnabled: true),
                                                 transport: fake) == nil)
    }

    @Test func requestDescriptionHidesHeaderValues() {
        let r = CLIProxyHTTPRequest(method: "GET", url: CLIProxyEndpoint.standard.url("/x"),
                                    headers: ["Authorization": "Bearer super-secret"])
        #expect(!String(describing: r).contains("super-secret"))
        #expect(!String(reflecting: r).contains("super-secret"))
    }

    @Test func managementKeyValidation() throws {
        #expect(try CLIProxyManagementKey.validated("  key-1 \n") == "key-1")
        for bad in ["", "   ", "a\r\nX-Evil: 1", String(repeating: "k", count: 1025)] {
            #expect(throws: CLIProxyError.invalidKey) { try CLIProxyManagementKey.validated(bad) }
        }
    }
}

/// Answers inside URLSession, so the real transport is exercised without a socket.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var seenPaths: [String] = []
    nonisolated(unsafe) static var seenAuthorization: [String] = []
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        Self.lock.withLock {
            Self.seenPaths.append(url.path)
            Self.seenAuthorization.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
        }
        if url.path == "/redirect" {
            let target = URL(string: "http://127.0.0.1:9/elsewhere")!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "X-CPA-VERSION": "8.1.28"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"status":"ok"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct CLIProxyTransportTests {
    @Test func realTransportRefusesRedirectsAndNonLoopback() async throws {
        let transport = URLSessionCLIProxyTransport(timeout: 2, protocolClasses: [StubURLProtocol.self])
        let ok = try await transport.send(CLIProxyHTTPRequest(method: "GET", url: CLIProxyEndpoint.standard.url("/healthz")))
        #expect(ok.status == 200)
        #expect(ok.header("X-CPA-Version") == "8.1.28")

        await #expect(throws: CLIProxyError.redirectRefused) {
            try await transport.send(CLIProxyHTTPRequest(method: "GET", url: CLIProxyEndpoint.standard.url("/redirect"),
                                                         headers: ["Authorization": "Bearer k"]))
        }
        #expect(!StubURLProtocol.seenPaths.contains("/elsewhere"))

        await #expect(throws: CLIProxyError.nonLoopback) {
            try await transport.send(CLIProxyHTTPRequest(method: "GET", url: URL(string: "http://example.com/healthz")!))
        }
        #expect(!StubURLProtocol.seenPaths.contains("/elsewhere"))
    }
}
