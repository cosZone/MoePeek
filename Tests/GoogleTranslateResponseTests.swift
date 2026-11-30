import Foundation
import Testing
@testable import MoePeek

@Suite struct GoogleTranslateResponseTests {
    @Test func buildsTranslateHTMLRequest() throws {
        let request = try GoogleTranslateProvider.makeTranslateHTMLRequest(
            text: "5 < 6 & \"quoted\"",
            sourceLanguage: "auto",
            targetLanguage: "zh-CN"
        )

        #expect(request.url == GoogleTranslateProvider.translateHTMLURL)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json+protobuf")
        #expect(request.value(forHTTPHeaderField: "X-Goog-Api-Key") == GoogleTranslateProvider.translateHTMLAPIKey)
        #expect(request.value(forHTTPHeaderField: "Accept") == "*/*")

        let body = try #require(request.httpBody)
        let payload = try #require(
            try JSONSerialization.jsonObject(with: body) as? [Any]
        )
        let query = try #require(payload.first as? [Any])
        let texts = try #require(query.first as? [String])

        #expect(texts == ["5 &lt; 6 &amp; &quot;quoted&quot;"])
        #expect(query[1] as? String == "auto")
        #expect(query[2] as? String == "zh-CN")
        #expect(payload[1] as? String == "wt_lib")
    }

    @Test func escapesAndDecodesHTMLEntitiesExactlyOnce() {
        let escaped = GoogleTranslateProvider.escapeHTML("A & B < C > D \"quoted\" O'Reilly")
        #expect(escaped == "A &amp; B &lt; C &gt; D &quot;quoted&quot; O&#39;Reilly")

        let decoded = GoogleTranslateProvider.decodeHTMLEntities(
            "A &amp; B &lt; C &gt; D &quot;quoted&quot; O&#39;Reilly &amp;lt;"
        )
        #expect(decoded == "A & B < C > D \"quoted\" O'Reilly &lt;")
    }

    @Test func decodesTranslateHTMLResponse() throws {
        let data = Data(#"[["乐观"],["en"]]"#.utf8)
        #expect(try GoogleTranslateProvider.translatedText(fromTranslateHTML: data) == "乐观")
    }

    @Test func decodesHTMLEncodedTranslateHTMLResponse() throws {
        let data = Data(#"[["\u003cstrong\u003e乐观\u003c/strong\u003e"]]"#.utf8)
        #expect(
            try GoogleTranslateProvider.translatedText(fromTranslateHTML: data)
                == "<strong>乐观</strong>"
        )
    }

    @Test(arguments: [
        "[]",
        #"[[""]]"#,
        #"{"sentences":[]}"#,
        "not json",
    ])
    func rejectsMissingTranslateHTMLResult(json: String) {
        do {
            _ = try GoogleTranslateProvider.translatedText(fromTranslateHTML: Data(json.utf8))
            Issue.record("A response without translated text must fail")
        } catch TranslationError.emptyResult {
            // Empty translations use the existing semantic error.
        } catch TranslationError.invalidResponse {
            // Malformed payloads use the existing response error.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func sanitizesRateLimitAndHTMLChallengeErrors() throws {
        let url = try #require(URL(string: "https://translate.google.com/translate_a/single"))
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=UTF-8"]
            )
        )
        let html = Data("<!DOCTYPE html><html><form id=\"captcha\"></form></html>".utf8)

        let error = GoogleTranslateProvider.userFacingAPIError(
            statusCode: 429,
            data: html,
            response: response
        )
        guard case .apiError(let statusCode, let message) = error else {
            Issue.record("Expected apiError")
            return
        }
        #expect(statusCode == 429)
        #expect(
            message == String(
                localized: "Google Translate is temporarily rate-limited. Try again later."
            )
        )
        #expect(!message.contains("<html"))
    }

    @Test func sanitizesNonRateLimitedHTMLChallenge() throws {
        let url = try #require(URL(string: "https://translate.google.com/translate_a/single"))
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 403,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=UTF-8"]
            )
        )
        let html = Data("<!DOCTYPE html><html></html>".utf8)

        let error = GoogleTranslateProvider.userFacingAPIError(
            statusCode: 403,
            data: html,
            response: response
        )
        guard case .apiError(let statusCode, let message) = error else {
            Issue.record("Expected apiError")
            return
        }
        #expect(statusCode == 403)
        #expect(!message.contains("<!DOCTYPE"))
    }
}
