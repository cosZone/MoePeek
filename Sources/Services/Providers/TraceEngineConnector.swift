import AppKit
import Foundation

/// Asks Trace Engine on this Mac for an API key, using its device-code flow.
/// Pure value-in, value-out — no dependency on Defaults or Keychain.
///
/// Adapted from Trace Engine's own kit (Apache-2.0):
/// https://github.com/YourTraceApps/trace-engine/tree/main/kit
@MainActor @Observable
final class TraceEngineConnector {
    struct Connection: Equatable {
        let baseURL: String
        let apiKey: String
    }

    enum Phase: Equatable {
        case idle
        /// Finding or opening Trace Engine.
        case starting
        /// Trace Engine shows the same code while it waits for approval.
        case waiting(code: String)
        case connected
        case failed(message: String)
    }

    static let downloadURL = "https://www.yourtraceapp.com/engine/"

    private(set) var phase: Phase = .idle

    var isConnecting: Bool {
        switch phase {
        case .starting, .waiting: true
        case .idle, .connected, .failed: false
        }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    private let session: URLSession
    private let stateDirectory: URL
    private let startTimeout: Duration
    private let openApp: @MainActor () -> Bool

    init(
        session: URLSession = loopbackSession,
        stateDirectory: URL = .applicationSupportDirectory.appending(path: "TraceEngine"),
        startTimeout: Duration = .seconds(20),
        openApp: @escaping @MainActor () -> Bool = TraceEngineConnector.openTraceEngine
    ) {
        self.session = session
        self.stateDirectory = stateDirectory
        self.startTimeout = startTimeout
        self.openApp = openApp
    }

    // MARK: - Actions

    /// `onConnect` runs once the request is approved, and never after `cancel()`.
    func connect(onConnect: @escaping @MainActor (Connection) -> Void) {
        task?.cancel()
        phase = .starting
        task = Task { [weak self] in
            do {
                guard let connection = try await self?.requestConnection() else { return }
                // `cancel()` also runs on the main actor, so it cannot slip in after this check.
                try Task.checkCancellation()
                self?.phase = .connected
                onConnect(connection)
            } catch {
                // Whoever cancelled has already set the phase.
                guard !Task.isCancelled else { return }
                self?.phase = .failed(message: error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isConnecting { phase = .idle }
    }

    // MARK: - Device-code flow

    private func requestConnection() async throws -> Connection {
        let port = try await findPort()
        let (status, data) = try await post(
            port: port,
            path: "/oauth/device_authorization",
            body: ["client_name": "MoePeek"]
        )
        guard status == 200,
              let device = try? JSONDecoder().decode(DeviceAuthorization.self, from: data),
              !device.userCode.isEmpty
        else {
            throw ConnectError(message: String(localized: "Trace Engine did not accept the request."))
        }
        try Task.checkCancellation()
        phase = .waiting(code: device.userCode)

        var interval = max(1, device.interval ?? 1)
        let deadline = ContinuousClock.now + .seconds(device.expiresIn)
        while ContinuousClock.now < deadline {
            let (status, data) = try await post(
                port: port,
                path: "/oauth/token",
                body: [
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "device_code": device.deviceCode,
                ]
            )
            if status == 200 {
                return try Self.connection(from: data)
            }
            switch (try? JSONDecoder().decode(TokenError.self, from: data))?.error {
            case "authorization_pending":
                break
            case "slow_down":
                interval += 1
            case "access_denied":
                throw ConnectError(message: String(localized: "The request was denied in Trace Engine."))
            case "expired_token":
                throw ConnectError.expired
            default:
                throw ConnectError(message: String(localized: "Trace Engine did not accept the request."))
            }
            try await Task.sleep(for: .seconds(interval))
        }
        throw ConnectError.expired
    }

    /// Only accepts an address on this Mac, so the key and translations are never sent elsewhere.
    private static func connection(from data: Data) throws -> Connection {
        guard let token = try? JSONDecoder().decode(Token.self, from: data),
              !token.accessToken.isEmpty,
              !token.accessToken.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URLComponents(string: token.baseURL),
              url.scheme == "http", url.host == "127.0.0.1", url.user == nil, url.password == nil
        else {
            throw ConnectError(message: String(localized: "Invalid response"))
        }
        return Connection(baseURL: token.baseURL, apiKey: token.accessToken)
    }

    private func findPort() async throws -> Int {
        if let port = readPort() { return port }
        try Task.checkCancellation()
        if openApp() {
            let deadline = ContinuousClock.now + startTimeout
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(500))
                if let port = readPort() { return port }
            }
        }
        throw ConnectError(
            message: String(localized: "Trace Engine is not running. Install it or open it, then try again.")
        )
    }

    /// Trace Engine records its port here while it is running.
    private func readPort() -> Int? {
        guard let data = try? Data(contentsOf: stateDirectory.appending(path: "gateway.json")),
              let port = (try? JSONDecoder().decode(GatewayFile.self, from: data))?.port,
              (1 ... 65_535).contains(port)
        else { return nil }
        return port
    }

    private func post(port: Int, path: String, body: [String: String]) async throws -> (Int, Data) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            throw TranslationError.invalidURL
        }
        var request = URLRequest(url: url)
        // Trace Engine holds each token request open for up to 10 seconds.
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        do {
            let (data, response) = try await session.data(for: request, delegate: RedirectBlocker())
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw ConnectError(
                message: String(localized: "Could not reach Trace Engine. Check that it is running.")
            )
        }
    }

    private static func openTraceEngine() -> Bool {
        guard let url = URL(string: "traceengine://connect"),
              NSWorkspace.shared.urlForApplication(toOpen: url) != nil
        else { return false }
        return NSWorkspace.shared.open(url)
    }
}

// MARK: - Networking

/// No cache, cookies or proxy: these requests stay on this Mac.
private let loopbackSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.connectionProxyDictionary = [:]
    return URLSession(configuration: config)
}()

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private struct ConnectError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    static var expired: ConnectError {
        ConnectError(message: String(localized: "The request was not approved in time. Try again."))
    }
}

// MARK: - Response Models

private struct GatewayFile: Decodable {
    let port: Int
}

private struct DeviceAuthorization: Decodable {
    let deviceCode: String
    let userCode: String
    let expiresIn: Int
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct Token: Decodable {
    let accessToken: String
    let baseURL: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case baseURL = "base_url"
    }
}

private struct TokenError: Decodable {
    let error: String
}
