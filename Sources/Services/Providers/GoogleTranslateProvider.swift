import Defaults
import Foundation
import SwiftUI

/// Google Translate provider using Google's web translation endpoints.
struct GoogleTranslateProvider: TranslationProvider {
    static let translateHTMLURL = URL(string: "https://translate-pa.googleapis.com/v1/translateHtml")!
    static let translateHTMLAPIKey = "AIzaSyATBXajvzQLTDHEQbcpq0Ihe0vWDHmO520"
    static let translateHTMLClient = "wt_lib"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    let id = "google"
    let displayName = "Google Translate"
    let iconSystemName = "g.circle.fill"
    let iconAssetName: String? = "Google"
    let category: ProviderCategory = .freeTranslation
    let supportsStreaming = false
    let isAvailable = true

    @MainActor
    var isConfigured: Bool { true }

    func translateStream(
        _ text: String,
        from sourceLang: String?,
        to targetLang: String
    ) -> AsyncThrowingStream<String, Error> {
        singleResultStream { [self] in try await translate(text, from: sourceLang, to: targetLang) }
    }

    @MainActor
    func makeSettingsView() -> AnyView {
        AnyView(GoogleTranslateSettingsView())
    }

    // MARK: - Translation

    func translate(_ text: String, from sourceLang: String?, to targetLang: String) async throws -> String {
        let sl = LanguageCodeMapping.resolve(sourceLang, using: LanguageCodeMapping.google) ?? "auto"
        let tl = LanguageCodeMapping.resolveTarget(targetLang, using: LanguageCodeMapping.google)

        let session = try await GoogleTranslateProxySession.shared.session(for: Self.proxySettings)
            ?? translationURLSession

        do {
            return try await translateUsingHTML(
                text,
                from: sl,
                to: tl,
                session: session
            )
        } catch let primaryError {
            if Task.isCancelled {
                throw CancellationError()
            }
            do {
                return try await translateUsingLegacyGTX(
                    text,
                    from: sl,
                    to: tl,
                    session: session
                )
            } catch let fallbackError {
                if Task.isCancelled {
                    throw CancellationError()
                }
                throw Self.preferredError(primary: primaryError, fallback: fallbackError)
            }
        }
    }

    // MARK: - Primary Endpoint

    private func translateUsingHTML(
        _ text: String,
        from sourceLanguage: String,
        to targetLanguage: String,
        session: URLSession
    ) async throws -> String {
        let request = try Self.makeTranslateHTMLRequest(
            text: text,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )
        let (data, response) = try await session.data(for: request)
        let httpResponse = try Self.requireHTTPResponse(response)

        guard httpResponse.statusCode == 200 else {
            throw Self.userFacingAPIError(
                statusCode: httpResponse.statusCode,
                data: data,
                response: httpResponse
            )
        }

        return try Self.translatedText(fromTranslateHTML: data)
    }

    // MARK: - Legacy Fallback

    private func translateUsingLegacyGTX(
        _ text: String,
        from sourceLanguage: String,
        to targetLanguage: String,
        session: URLSession
    ) async throws -> String {
        guard var components = URLComponents(string: "https://translate.google.com/translate_a/single") else {
            throw TranslationError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: sourceLanguage),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "dj", value: "1"),
            URLQueryItem(name: "ie", value: "UTF-8"),
            URLQueryItem(name: "q", value: text),
        ]

        guard let url = components.url else {
            throw TranslationError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        let httpResponse = try Self.requireHTTPResponse(response)
        guard httpResponse.statusCode == 200 else {
            throw Self.userFacingAPIError(
                statusCode: httpResponse.statusCode,
                data: data,
                response: httpResponse
            )
        }

        let json = try JSONDecoder().decode(GTXResponse.self, from: data)
        let translated = json.sentences.compactMap(\.trans).joined()

        guard !translated.isEmpty else {
            throw TranslationError.emptyResult
        }
        return translated
    }

    // MARK: - Request Helpers

    static func makeTranslateHTMLRequest(
        text: String,
        sourceLanguage: String,
        targetLanguage: String
    ) throws -> URLRequest {
        let body: [Any] = [
            [[escapeHTML(text)], sourceLanguage, targetLanguage],
            translateHTMLClient,
        ]

        var request = URLRequest(url: translateHTMLURL)
        request.timeoutInterval = 15
        request.httpMethod = "POST"
        request.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(translateHTMLAPIKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: - Response And Error Helpers

    static func translatedText(fromTranslateHTML data: Data) throws -> String {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let translations = payload.first as? [Any],
              let translated = translations.first as? String
        else {
            throw TranslationError.invalidResponse
        }

        let decoded = decodeHTMLEntities(translated)
        guard !decoded.isEmpty else {
            throw TranslationError.emptyResult
        }
        return decoded
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func decodeHTMLEntities(_ text: String) -> String {
        var result = ""
        var cursor = text.startIndex

        while let ampersand = text[cursor...].firstIndex(of: "&") {
            result.append(contentsOf: text[cursor..<ampersand])
            guard let semicolon = text[ampersand...].firstIndex(of: ";"),
                  text.distance(from: ampersand, to: semicolon) <= 10
            else {
                result.append("&")
                cursor = text.index(after: ampersand)
                continue
            }

            let entity = String(text[text.index(after: ampersand)..<semicolon])
            if let decoded = decodedHTMLEntity(entity) {
                result.append(contentsOf: decoded)
                cursor = text.index(after: semicolon)
            } else {
                result.append("&")
                cursor = text.index(after: ampersand)
            }
        }

        result.append(contentsOf: text[cursor...])
        return result
    }

    static func userFacingAPIError(
        statusCode: Int,
        data: Data,
        response: HTTPURLResponse
    ) -> TranslationError {
        let message: String
        switch statusCode {
        case 401, 403:
            message = String(
                localized: "Google Translate denied the request. Check the service configuration or try later."
            )
        case 429:
            message = String(localized: "Google Translate is temporarily rate-limited. Try again later.")
        case 400:
            message = String(localized: "Google Translate rejected the request.")
        case 500...599:
            message = String(localized: "Google Translate is temporarily unavailable. Try again later.")
        default:
            message = Self.isHTMLChallengeResponse(data: data, response: response)
                ? String(localized: "Google Translate returned a verification page. Try again later.")
                : String(localized: "Google Translate request failed.")
        }
        return .apiError(statusCode: statusCode, message: message)
    }

    private static func requireHTTPResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslationError.invalidResponse
        }
        return httpResponse
    }

    private static func isHTMLChallengeResponse(
        data: Data,
        response: HTTPURLResponse
    ) -> Bool {
        if response.value(forHTTPHeaderField: "Content-Type")?.localizedCaseInsensitiveContains("text/html") == true {
            return true
        }
        let prefix = String(decoding: data.prefix(128), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }

    private static func decodedHTMLEntity(_ entity: String) -> String? {
        switch entity.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos", "#39", "#x27": return "'"
        case "nbsp": return "\u{00A0}"
        default:
            break
        }

        let numeric: String
        let radix: Int
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            numeric = String(entity.dropFirst(2))
            radix = 16
        } else if entity.hasPrefix("#") {
            numeric = String(entity.dropFirst())
            radix = 10
        } else {
            return nil
        }

        guard let value = UInt32(numeric, radix: radix),
              let scalar = Unicode.Scalar(value)
        else {
            return nil
        }
        return String(scalar)
    }

    private static func preferredError(primary: Error, fallback: Error) -> Error {
        let errors = [primary, fallback].compactMap { $0 as? TranslationError }
        if let rateLimitError = errors.first(where: {
            if case .apiError(statusCode: 429, message: _) = $0 { return true }
            return false
        }) {
            return rateLimitError
        }
        if let deniedError = errors.first(where: {
            if case .apiError(statusCode: 403, message: _) = $0 { return true }
            return false
        }) {
            return deniedError
        }
        return fallback
    }

    @MainActor
    static var proxySettings: GoogleTranslateProxySettings {
        GoogleTranslateProxySettings(
            enabled: Defaults[.googleProxyEnabled],
            host: Defaults[.googleProxyHost],
            port: Defaults[.googleProxyPort]
        )
    }
}

// MARK: - Response Model

private struct GTXResponse: Decodable {
    let sentences: [Sentence]

    struct Sentence: Decodable {
        let trans: String?
    }
}

// MARK: - Settings View

private struct GoogleTranslateSettingsView: View {
    @Default(.googleProxyEnabled) private var proxyEnabled
    @Default(.googleProxyHost) private var proxyHost
    @Default(.googleProxyPort) private var proxyPort

    @State private var testID: UUID?
    @State private var testMessage: String?
    @State private var testSucceeded = false

    private var proxyError: String? {
        do {
            _ = try GoogleTranslateProvider.proxySettings.configuration()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        Form {
            Section("Status") {
                Label("Free, no API key needed.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
                Text("Uses unofficial Google Translate API, may be rate-limited.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("HTTP Proxy") {
                Toggle("Use a custom HTTP proxy", isOn: $proxyEnabled)
                if proxyEnabled {
                    TextField("Proxy Host", text: $proxyHost)
                    TextField("Proxy Port", text: $proxyPort)
                    Text("For a local proxy, use 127.0.0.1 and its HTTP or mixed port. Authentication is not supported.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let proxyError {
                        Label(proxyError, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Text("Applies only to Google Translate. When disabled, existing system and per-app proxy routing is used.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button {
                        testMessage = nil
                        testID = UUID()
                    } label: {
                        Label("Test Connection", systemImage: "bolt.horizontal")
                    }
                    .disabled(testID != nil || proxyError != nil)
                    if testID != nil {
                        ProgressView().controlSize(.small)
                    }
                }
                if let testMessage {
                    Label(testMessage, systemImage: testSucceeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(testSucceeded ? .green : .red)
                        .font(.caption)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: testID) {
            guard let currentTestID = testID else { return }
            do {
                _ = try await GoogleTranslateProvider().translate("Hello", from: "en", to: "zh-Hans")
                guard !Task.isCancelled, testID == currentTestID else { return }
                testSucceeded = true
                testMessage = String(localized: "Connection successful")
            } catch {
                guard !Task.isCancelled, testID == currentTestID else { return }
                testSucceeded = false
                testMessage = error.localizedDescription
            }
            testID = nil
        }
        .onChange(of: proxyEnabled) { resetTest() }
        .onChange(of: proxyHost) { resetTest() }
        .onChange(of: proxyPort) { resetTest() }
        .onDisappear { resetTest() }
    }

    private func resetTest() {
        testID = nil
        testMessage = nil
    }
}
