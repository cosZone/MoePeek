import Defaults
import Foundation
import SwiftUI

/// Local LLM server with an OpenAI-compatible API and no API key: LM Studio
/// (default: http://localhost:1234/v1), or another local server such as Rapid-MLX
/// (default: http://localhost:8000/v1) via `LMStudioProvider.rapidMLX`.
struct LMStudioProvider: ParallelModelProvider {
    let id: String
    let displayName: String
    let iconSystemName = "cpu"
    let iconAssetName: String?
    let category: ProviderCategory = .llm
    let supportsStreaming = true
    let isAvailable = true

    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let systemPromptKey: Defaults.Key<String>
    private let defaultBaseURL: String
    private let downloadURL: String

    init(
        id: String = "lmstudio",
        displayName: String = "LM Studio",
        iconAssetName: String? = "LMStudio",
        defaultBaseURL: String = "http://localhost:1234/v1",
        downloadURL: String = "https://lmstudio.ai"
    ) {
        self.id = id
        self.displayName = displayName
        self.iconAssetName = iconAssetName
        self.defaultBaseURL = defaultBaseURL
        self.downloadURL = downloadURL
        self.baseURLKey = .init("provider_\(id)_baseURL", default: defaultBaseURL)
        self.modelKey = .init("provider_\(id)_model", default: "")
        self.enabledModelsKey = .init("provider_\(id)_enabledModels", default: [])
        self.systemPromptKey = .init(
            "provider_\(id)_systemPrompt",
            default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
        )
    }

    /// Rapid-MLX, a local inference server for Apple Silicon (`rapid-mlx serve <model> --port 8000`).
    static let rapidMLX = LMStudioProvider(
        id: "rapidmlx",
        displayName: "Rapid-MLX",
        iconAssetName: nil,
        defaultBaseURL: "http://localhost:8000/v1",
        downloadURL: "https://github.com/raullenchai/Rapid-MLX"
    )

    var resolvedBaseURL: String {
        Defaults[baseURLKey].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    @MainActor
    var isConfigured: Bool { !Defaults[modelKey].isEmpty }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        translateStream(text, from: sourceLang, to: targetLang, model: Defaults[modelKey])
    }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String,
        model: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let baseURL = resolvedBaseURL
                do {
                    guard !model.isEmpty else {
                        throw TranslationError.apiError(
                            statusCode: 0,
                            message: String(localized: "No model selected. Please select a model in Settings.")
                        )
                    }

                    guard let url = URL(string: "\(baseURL)/chat/completions") else {
                        throw TranslationError.invalidURL
                    }

                    let systemPrompt = resolveSystemPrompt(template: Defaults[systemPromptKey], targetLang: targetLang)

                    let body: [String: Any] = [
                        "model": model,
                        "stream": true,
                        "messages": [
                            ["role": "system", "content": systemPrompt],
                            ["role": "user", "content": text],
                        ],
                    ]

                    var request = URLRequest(url: url)
                    request.timeoutInterval = 60
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await translationURLSession.bytes(for: request)
                    try await streamOpenAISSE(bytes, response: response, to: continuation)
                    continuation.finish()
                } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .timedOut {
                    continuation.finish(throwing: TranslationError.apiError(
                        statusCode: 0,
                        message: String(localized: "\(displayName) server not running at \(baseURL)")
                    ))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(LocalLLMSettingsView(
            config: LocalLLMSettingsConfig(
                baseURLPlaceholder: defaultBaseURL,
                serverCheckPath: "/models",
                providerName: displayName,
                downloadURL: downloadURL,
                downloadLabel: String(localized: "Download \(displayName)")
            ),
            baseURLKey: baseURLKey,
            modelKey: modelKey,
            enabledModelsKey: enabledModelsKey,
            systemPromptKey: systemPromptKey,
            fetchModels: fetchModels
        ))
    }

    /// Fetch available models from the server's OpenAI-compatible `/models` endpoint.
    func fetchModels() async throws -> [String] {
        guard let url = URL(string: "\(resolvedBaseURL)/models") else {
            throw TranslationError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5

        let (data, response) = try await translationURLSession.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        guard httpResponse.statusCode == 200 else {
            throw TranslationError.apiError(
                statusCode: httpResponse.statusCode,
                message: String(data: data, encoding: .utf8) ?? ""
            )
        }

        let decoded = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
        return decoded.data.map(\.id).sorted()
    }
}

// MARK: - Response Models

private struct OpenAIModelsResponse: Decodable {
    let data: [Model]

    struct Model: Decodable {
        let id: String
    }
}

