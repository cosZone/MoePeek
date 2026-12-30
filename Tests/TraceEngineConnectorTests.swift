import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MoePeek

@MainActor
@Suite(.serialized) struct TraceEngineConnectorTests {
    private typealias Connection = TraceEngineConnector.Connection

    @Test func returnsTheAddressAndKeyOnceApproved() async throws {
        let harness = try Harness(replies: [
            .deviceCode,
            .json(400, #"{"error":"authorization_pending"}"#),
            .json(200, #"{"access_token":"test-key","base_url":"http://127.0.0.1:47931/v1"}"#),
        ])
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { harness.connector.phase == .waiting(code: "TULIP-42") }
        try await waitUntil { harness.connector.phase == .connected }

        #expect(harness.connections == [Connection(baseURL: "http://127.0.0.1:47931/v1", apiKey: "test-key")])
        #expect(StubURLProtocol.requestedURLs == [
            "http://127.0.0.1:47931/oauth/device_authorization",
            "http://127.0.0.1:47931/oauth/token",
            "http://127.0.0.1:47931/oauth/token",
        ])
    }

    @Test(arguments: [
        "http://192.168.1.20:47631/v1",
        "http://localhost:47631/v1",
        "https://127.0.0.1:47631/v1",
        "http://127.0.0.1.example.com/v1",
        "http://127.0.0.1@example.com/v1",
        "http://user:pass@127.0.0.1:47631/v1",
    ])
    func refusesAnAddressThatIsNotThisMac(baseURL: String) async throws {
        let harness = try Harness(replies: [
            .deviceCode,
            .json(200, #"{"access_token":"test-key","base_url":"\#(baseURL)"}"#),
        ])
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { !harness.connector.isConnecting }

        guard case .failed = harness.connector.phase else {
            Issue.record("Expected \(baseURL) to be refused, got \(harness.connector.phase)")
            return
        }
        #expect(harness.connections.isEmpty)
    }

    @Test func doesNotFollowRedirects() async throws {
        let harness = try Harness(replies: [.redirect("http://example.com/oauth/device_authorization")])
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { !harness.connector.isConnecting }

        #expect(StubURLProtocol.requestedURLs == ["http://127.0.0.1:47931/oauth/device_authorization"])
        #expect(harness.connections.isEmpty)
    }

    @Test(arguments: ["access_denied", "expired_token", "server_error"])
    func stopsWhenTheRequestIsNotApproved(error: String) async throws {
        let harness = try Harness(replies: [.deviceCode, .json(400, #"{"error":"\#(error)"}"#)])
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { !harness.connector.isConnecting }

        guard case .failed = harness.connector.phase else {
            Issue.record("Expected a failure for \(error), got \(harness.connector.phase)")
            return
        }
        #expect(harness.connections.isEmpty)
    }

    @Test func cancelBeforeTheCodeNeverOpensTraceEngine() async throws {
        let harness = try Harness(port: nil, replies: [])
        defer { harness.tearDown() }

        harness.connect()
        harness.connector.cancel()
        try await Task.sleep(for: .milliseconds(100))

        #expect(harness.connector.phase == .idle)
        #expect(harness.openCount == 0)
        #expect(StubURLProtocol.requestedURLs.isEmpty)
    }

    @Test func cancelWhileWaitingSavesNothing() async throws {
        let harness = try Harness(replies: [
            .deviceCode,
            .json(200, #"{"access_token":"test-key","base_url":"http://127.0.0.1:47931/v1"}"#, delay: 0.3),
        ])
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { StubURLProtocol.requestedURLs.count == 2 }
        harness.connector.cancel()
        #expect(harness.connector.phase == .idle)
        try await Task.sleep(for: .milliseconds(500))

        #expect(harness.connector.phase == .idle)
        #expect(harness.connections.isEmpty)
    }

    /// The settings window drops its content when it closes, as `SettingsWindowController` does.
    @Test func closingTheWindowWhileWaitingSavesNothing() async throws {
        let harness = try Harness(replies: [
            .deviceCode,
            .json(200, #"{"access_token":"test-key","base_url":"http://127.0.0.1:47931/v1"}"#, delay: 0.5),
        ])
        defer { harness.tearDown() }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let connector = harness.connector!
        window.contentView = NSHostingView(rootView: TraceEngineConnectView(connector: connector) { _ in })
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))

        harness.connect()
        try await waitUntil { StubURLProtocol.requestedURLs.count == 2 }
        window.contentView = nil
        try await waitUntil { connector.phase == .idle }
        try await Task.sleep(for: .milliseconds(700))

        #expect(connector.phase == .idle)
        #expect(harness.connections.isEmpty)
    }

    @Test func opensTraceEngineWhenItIsNotRunning() async throws {
        let harness = try Harness(port: nil, replies: [
            .deviceCode,
            .json(400, #"{"error":"authorization_pending"}"#),
        ])
        defer { harness.tearDown() }
        harness.onOpen = { try? harness.writePort(47_931) }

        harness.connect()
        try await waitUntil { harness.connector.phase == .waiting(code: "TULIP-42") }
        harness.connector.cancel()

        #expect(harness.openCount == 1)
    }

    @Test func explainsWhenTraceEngineIsMissing() async throws {
        let harness = try Harness(port: nil, replies: [], canOpen: false)
        defer { harness.tearDown() }

        harness.connect()
        try await waitUntil { !harness.connector.isConnecting }

        guard case .failed = harness.connector.phase else {
            Issue.record("Expected a failure, got \(harness.connector.phase)")
            return
        }
        #expect(harness.openCount == 1)
        #expect(StubURLProtocol.requestedURLs.isEmpty)
    }

    @Test func providerIsRegisteredWithItsOwnKeys() throws {
        let provider = try #require(
            TranslationProviderRegistry.builtIn().provider(withID: "traceengine") as? OpenAICompatibleProvider
        )
        #expect(provider.supportsTraceConnect)
        #expect(provider.baseURLKey.defaultValue == "http://127.0.0.1:47631/v1")
        #expect(provider.modelKey.defaultValue == "default")
        #expect(provider.apiKeyKey.name == "provider_traceengine_apiKey")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "Timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

// MARK: - Helpers

@MainActor
private final class Harness {
    private(set) var connector: TraceEngineConnector!
    private(set) var connections: [TraceEngineConnector.Connection] = []
    private(set) var openCount = 0
    var onOpen: () -> Void = {}

    private let session: URLSession
    private let directory: URL

    init(port: Int? = 47_931, replies: [StubURLProtocol.Reply], canOpen: Bool = true) throws {
        StubURLProtocol.reset(replies)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let port { try writePort(port) }
        connector = TraceEngineConnector(
            session: session,
            stateDirectory: directory,
            openApp: { [weak self] in
                self?.openCount += 1
                self?.onOpen()
                return canOpen
            }
        )
    }

    func connect() {
        connector.connect { [weak self] in self?.connections.append($0) }
    }

    func writePort(_ port: Int) throws {
        try Data(#"{"port":\#(port)}"#.utf8).write(to: directory.appending(path: "gateway.json"))
    }

    func tearDown() {
        connector.cancel()
        onOpen = {}
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int
        var headers = ["Content-Type": "application/json"]
        var body = ""
        var delay: TimeInterval = 0

        static let deviceCode = json(
            200,
            #"{"device_code":"device","user_code":"TULIP-42","expires_in":60,"interval":1}"#
        )

        static func json(_ status: Int, _ body: String, delay: TimeInterval = 0) -> Reply {
            Reply(status: status, body: body, delay: delay)
        }

        static func redirect(_ location: String) -> Reply {
            Reply(status: 307, headers: ["Location": location])
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var urls: [String] = []

    static var requestedURLs: [String] { lock.withLock { urls } }

    static func reset(_ newReplies: [Reply]) {
        lock.withLock {
            replies = newReplies
            urls = []
        }
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let reply = Self.lock.withLock { () -> Reply? in
            Self.urls.append(url.absoluteString)
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        guard let reply, let response = HTTPURLResponse(
            url: url,
            statusCode: reply.status,
            httpVersion: nil,
            headerFields: reply.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if reply.delay > 0 { Thread.sleep(forTimeInterval: reply.delay) }
        if let location = reply.headers["Location"], let target = URL(string: location) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
