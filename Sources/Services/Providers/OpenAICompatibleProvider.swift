import Defaults
import Foundation
import SwiftUI

/// A parameterized provider for any OpenAI-compatible API (OpenAI, DeepSeek, etc.).
struct OpenAICompatibleProvider: ParallelModelProvider {
    let id: String
    let displayName: String
    let iconSystemName: String
    let iconAssetName: String?
    let isCustom: Bool
    let supportsStreaming = true
    let isAvailable = true

    /// Extra HTTP headers to add to all requests (e.g. OpenRouter's X-Title for app attribution).
    let extraHeaders: [String: String]?

    var category: ProviderCategory { isCustom ? .custom : .llm }
    var isDeletable: Bool { isCustom }

    // Namespaced Defaults keys
    let baseURLKey: Defaults.Key<String>
    let modelKey: Defaults.Key<String>
    let enabledModelsKey: Defaults.Key<Set<String>>
    let systemPromptKey: Defaults.Key<String>
    let apiKeyKey: Defaults.Key<String>
    let guideURL: String?
    /// Shows the Connect Trace button, which fills in the base URL and API key.
    let supportsTraceConnect: Bool

    /// All UserDefaults suffixes used by this provider type.
    private static let defaultsSuffixes = ["baseURL", "apiKey", "model", "enabledModels", "systemPrompt"]

    /// Remove all UserDefaults keys associated with the given provider id.
    /// Uses `UserDefaults.standard` directly because the Defaults library
    /// does not expose an API for removing keys by name.
    static func cleanupDefaults(for id: String) {
        for suffix in defaultsSuffixes {
            UserDefaults.standard.removeObject(forKey: "provider_\(id)_\(suffix)")
        }
    }

    init(
        id: String,
        displayName: String,
        iconSystemName: String = "globe",
        iconAssetName: String? = nil,
        defaultBaseURL: String,
        defaultModel: String,
        guideURL: String? = nil,
        isCustom: Bool = false,
        extraHeaders: [String: String]? = nil,
        supportsTraceConnect: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.iconSystemName = iconSystemName
        self.iconAssetName = iconAssetName
        self.isCustom = isCustom
        self.extraHeaders = extraHeaders
        self.baseURLKey = .init("provider_\(id)_baseURL", default: defaultBaseURL)
        self.modelKey = .init("provider_\(id)_model", default: defaultModel)
        self.enabledModelsKey = .init("provider_\(id)_enabledModels", default: [])
        self.systemPromptKey = .init(
            "provider_\(id)_systemPrompt",
            default: "Translate the following text to {targetLang}. Only output the translation, nothing else."
        )
        self.apiKeyKey = .init("provider_\(id)_apiKey", default: "")
        self.guideURL = guideURL
        self.supportsTraceConnect = supportsTraceConnect
    }

    /// Trace Engine, which runs models on the computers you own. The `default` model is the one chosen in Trace Engine.
    static let traceEngine = OpenAICompatibleProvider(
        id: "traceengine",
        displayName: "Trace Engine",
        iconSystemName: "cpu",
        iconAssetName: "TraceEngine",
        defaultBaseURL: "http://127.0.0.1:47631/v1",
        defaultModel: "default",
        supportsTraceConnect: true
    )

    init(definition: CustomProviderDefinition) {
        self.init(
            id: definition.id,
            displayName: definition.name,
            iconSystemName: "server.rack",
            iconAssetName: nil,
            defaultBaseURL: definition.defaultBaseURL,
            defaultModel: definition.defaultModel,
            isCustom: true,
            extraHeaders: nil
        )
    }

    @MainActor
    var isConfigured: Bool {
        !Defaults[apiKeyKey].isEmpty
    }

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
                do {
                    let request = try buildRequest(text: text, sourceLang: sourceLang, targetLang: targetLang, model: model)
                    let (bytes, response) = try await translationURLSession.bytes(for: request)
                    try await streamOpenAISSE(bytes, response: response, to: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(OpenAICompatibleSettingsView(provider: self))
    }

    // MARK: - Private

    private func buildRequest(text: String, sourceLang: String?, targetLang: String, model: String) throws -> URLRequest {
        let baseURL = Defaults[baseURLKey].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw TranslationError.invalidURL
        }
        let apiKey = Defaults[apiKeyKey]
        guard !apiKey.isEmpty else {
            throw TranslationError.missingAPIKey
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
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (name, value) in extraHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
