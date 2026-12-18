import Foundation
import Testing
@testable import MoePeek

@Suite struct GoogleTranslateResponseTests {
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

    @Test func detectsHTMLChallengeWithHTTP200() throws {
        let url = try #require(URL(string: "https://translate.google.com/translate_a/single"))
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )
        )
        let html = Data("  <!DOCTYPE html><html>captcha</html>".utf8)
        #expect(GoogleTranslateProvider.isHTMLChallengeResponse(data: html, response: response))

        let error = GoogleTranslateProvider.userFacingAPIError(
            statusCode: 200,
            data: html,
            response: response
        )
        guard case .apiError(let statusCode, let message) = error else {
            Issue.record("Expected apiError")
            return
        }
        #expect(statusCode == 200)
        #expect(
            message == String(
                localized: "Google Translate returned a verification page. Try again later."
            )
        )
    }
}
