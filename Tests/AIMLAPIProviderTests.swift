import Foundation
import Testing
@testable import MoePeek

@MainActor
@Suite struct AIMLAPIProviderTests {
    private func aimlapiProvider() throws -> OpenAICompatibleProvider {
        let registry = TranslationProviderRegistry.builtIn()
        let provider = try #require(registry.providers.first { $0.id == "aimlapi" })
        return try #require(provider as? OpenAICompatibleProvider)
    }

    @Test func builtInRegistryIncludesAIMLAPI() throws {
        let provider = try aimlapiProvider()

        #expect(provider.displayName == "AI/ML API")
        #expect(provider.iconAssetName == "AIMLAPI")
        #expect(provider.category == .llm)
        #expect(!provider.isDeletable)
        #expect(provider.baseURLKey.defaultValue == "https://api.aimlapi.com/v1")
        #expect(provider.modelKey.defaultValue == "openai/gpt-4o-mini")
        #expect(provider.guideURL == "https://aimlapi.com/app/keys")
    }

    @Test func aimlapiSendsNoExtraHeaders() throws {
        let provider = try aimlapiProvider()
        #expect(provider.extraHeaders == nil)
    }

    @Test func aimlapiConnectionTestHitsOnlyTheAIMLAPIHost() async throws {
        let provider = try aimlapiProvider()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AIMLAPITestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let manager = OpenAIConnectionManager(session: session)

        await manager.testConnection(
            baseURL: provider.baseURLKey.defaultValue,
            apiKey: "test-key",
            model: provider.modelKey.defaultValue,
            extraHeaders: provider.extraHeaders
        )

        guard case .success = manager.testResult else {
            Issue.record("AI/ML API connection test failed: \(String(describing: manager.testResult))")
            return
        }
    }
}

private final class AIMLAPITestURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let onAIMLAPIHost = url.scheme == "https" && url.host == "api.aimlapi.com"
            #expect(onAIMLAPIHost, "Request left api.aimlapi.com: \(url)")
            #expect(url.absoluteString == "https://api.aimlapi.com/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "HTTP-Referer") == nil)

            let authorized = onAIMLAPIHost && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key"
            let status = authorized ? 200 : 401
            let body = authorized
                ? #"{"choices":[{"message":{"content":"Hi!"}}]}"#
                : #"{"error":{"message":"Invalid API key"}}"#
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
