import Foundation

/// Shared manager for fetching models and testing connections against an OpenAI-compatible API.
/// Pure value-in, value-out — no dependency on Defaults or Keychain.
@MainActor @Observable
final class OpenAIConnectionManager {
    private let session: URLSession

    init(session: URLSession = translationURLSession) {
        self.session = session
    }

    // MARK: - Model Fetching State

    var fetchedModels: [String] = []
    var isFetchingModels = false
    var modelFetchError: String?

    // MARK: - Connection Test State

    var isTestingConnection = false
    var testResult: TestResult?

    enum TestResult: Equatable {
        case success(latencyMs: Int)
        case failure(message: String)
    }

    // MARK: - Actions

    func fetchModels(baseURL: String, apiKey: String, extraHeaders: [String: String]? = nil, silent: Bool = false) async {
        guard !isFetchingModels else { return }
        guard let url = validatedURL(base: baseURL, path: "/models", apiKey: apiKey) else {
            if !silent {
                modelFetchError = String(localized: "Please enter a valid Base URL (starting with http:// or https://) and API Key")
            }
            return
        }

        isFetchingModels = true
        modelFetchError = nil
        defer { isFetchingModels = false }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                if !silent { modelFetchError = String(localized: "Invalid response") }
                return
            }
            guard httpResponse.statusCode == 200 else {
                if !silent { modelFetchError = String(localized: "Request failed (\(httpResponse.statusCode))") }
                return
            }
            let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
            fetchedModels = decoded.data.map(\.id).sorted()
        } catch is DecodingError {
            if !silent { modelFetchError = String(localized: "Invalid response format") }
        } catch {
            if !silent { modelFetchError = String(localized: "Network error: \(error.localizedDescription)") }
        }
    }

    func testConnection(baseURL: String, apiKey: String, model: String, extraHeaders: [String: String]? = nil) async {
        guard !isTestingConnection else { return }
        guard !model.isEmpty,
              let url = validatedURL(base: baseURL, path: "/chat/completions", apiKey: apiKey) else {
            testResult = .failure(message: String(localized: "Please fill in the complete configuration (URL must start with http:// or https://)"))
            return
        }

        isTestingConnection = true
        testResult = nil
        defer { isTestingConnection = false }

        do {
            let initialResult = try await sendConnectionTest(
                url: url,
                apiKey: apiKey,
                model: model,
                tokenLimitField: "max_tokens",
                extraHeaders: extraHeaders
            )
            switch initialResult {
            case .success(let latencyMs):
                testResult = .success(latencyMs: latencyMs)
            case .failure(let statusCode, let message)
                where Self.shouldRetryWithMaxCompletionTokens(statusCode: statusCode, message: message):
                let retryResult = try await sendConnectionTest(
                    url: url,
                    apiKey: apiKey,
                    model: model,
                    tokenLimitField: "max_completion_tokens",
                    extraHeaders: extraHeaders
                )
                switch retryResult {
                case .success(let latencyMs):
                    testResult = .success(latencyMs: latencyMs)
                case .failure(_, let retryMessage):
                    testResult = .failure(message: retryMessage)
                }
            case .failure(_, let message):
                testResult = .failure(message: message)
            }
        } catch {
            testResult = .failure(message: error.localizedDescription)
        }
    }

    func clearModels() {
        fetchedModels = []
        modelFetchError = nil
        testResult = nil
    }

    // MARK: - Private

    private enum ConnectionProbeOutcome {
        case success(latencyMs: Int)
        case failure(statusCode: Int?, message: String)
    }

    private func sendConnectionTest(
        url: URL,
        apiKey: String,
        model: String,
        tokenLimitField: String,
        extraHeaders: [String: String]?
    ) async throws -> ConnectionProbeOutcome {
        let body: [String: Any] = [
            "model": model,
            // Requesty requires at least 16 tokens for some OpenAI models.
            tokenLimitField: 16,
            "stream": false,
            "messages": [
                ["role": "user", "content": "Hi"],
            ],
        ]

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            return .failure(statusCode: nil, message: String(localized: "Request build failed"))
        }

        let start = ContinuousClock.now
        let (data, response) = try await session.data(for: request)
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))

        guard let httpResponse = response as? HTTPURLResponse else {
            return .failure(statusCode: nil, message: String(localized: "Invalid response"))
        }
        guard httpResponse.statusCode == 200 else {
            let message: String
            if let decoded = try? JSONDecoder().decode(OpenAIErrorResponse.self, from: data) {
                message = "HTTP \(httpResponse.statusCode): \(decoded.error.message)"
            } else {
                let bodyText = String(data: data, encoding: .utf8) ?? ""
                let preview = String(bodyText.prefix(200))
                message = "HTTP \(httpResponse.statusCode): \(preview)"
            }
            return .failure(statusCode: httpResponse.statusCode, message: message)
        }
        return .success(latencyMs: ms)
    }

    static func shouldRetryWithMaxCompletionTokens(statusCode: Int?, message: String) -> Bool {
        guard statusCode == 400 else { return false }
        let normalized = message.lowercased()
        return normalized.contains("max_tokens") && normalized.contains("max_completion_tokens")
    }

    private func validatedURL(base: String, path: String, apiKey: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .init(charactersIn: "/"))
        guard trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
              !apiKey.isEmpty else { return nil }
        return URL(string: "\(trimmed)\(path)")
    }
}

// MARK: - Error Response

private struct OpenAIErrorResponse: Decodable {
    let error: ErrorBody
    struct ErrorBody: Decodable {
        let message: String
    }
}

// MARK: - Models Response

private struct ModelsResponse: Decodable {
    let data: [ModelEntry]
    struct ModelEntry: Decodable {
        let id: String
    }
}
