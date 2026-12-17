import XCTest
@testable import FieldHT

final class RepeaterBookServiceTests: XCTestCase {
    func testOnlyAuthorizationErrorsSuggestManagingTokens() {
        XCTAssertTrue(RepeaterBookError.missingAPIToken.needsTokenReview)
        for status in [401, 403] {
            XCTAssertTrue(RepeaterBookError.apiError(statusCode: status).needsTokenReview)
        }
        XCTAssertFalse(RepeaterBookError.rateLimited.needsTokenReview)
        XCTAssertFalse(RepeaterBookError.apiError(statusCode: 503).needsTokenReview)
    }

    func testTokenPasteBoundaries() {
        XCTAssertEqual(RepeaterBookCredential.normalized("  rbuapp_fixture\n"), "rbuapp_fixture")
        for invalid in ["", "rbuapp_", "rbuapp_one two", "rbuapp_a\nb", "other_fixture"] {
            XCTAssertNil(RepeaterBookCredential.normalized(invalid))
        }
    }

    override func tearDown() {
        MockRepeaterBookProtocol.requestHandler = nil
        super.tearDown()
    }

    func testExtractsOneCompleteCallsignFromChannelName() {
        XCTAssertEqual(RepeaterBookService.callsign(inChannelName: "W1AW_MAIN"), "W1AW")
        XCTAssertEqual(RepeaterBookService.callsign(inChannelName: "K6BJ VHF"), "K6BJ")
        XCTAssertEqual(RepeaterBookService.callsign(inChannelName: "VHF-k6bj"), "K6BJ")
        XCTAssertEqual(RepeaterBookService.callsign(inChannelName: " W1AW "), "W1AW")
        XCTAssertNil(RepeaterBookService.callsign(inChannelName: "W1AW_K6BJ"))
        XCTAssertNil(RepeaterBookService.callsign(inChannelName: "W1AWMAIN"))
        XCTAssertNil(RepeaterBookService.callsign(inChannelName: "LOCAL VHF"))
    }

    func testRequestUsesExactRegisteredUserAgentAndAnalogCallsignScope() async throws {
        MockRepeaterBookProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "www.repeaterbook.com")
            XCTAssertEqual(url.path, "/api/export.php")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-RB-App-Token"), "rbuapp_test_token")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "User-Agent"),
                "FieldHT/1.32 (+https://github.com/RCGV1/FieldHT; benjaminfaer@gmail.com)"
            )
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
                URLQueryItem(name: "callsign", value: "W1AW"),
                URLQueryItem(name: "mode", value: "analog")
            ])
            return try Self.reply(to: request, body: #"{"results":[]}"#)
        }

        let result = try await service(token: " rbuapp_test_token ").searchByCallsign(" w1aw ")
        XCTAssertTrue(result.isEmpty)
    }

    func testKeepsDistinctAnalogListingsForTheSameCallsign() async throws {
        MockRepeaterBookProtocol.requestHandler = { request in
            try Self.reply(to: request, body: """
                {"count":"4","results":[
                  {"Callsign":"W1AW","Nearest City":"Newington","State":"Connecticut",
                   "Landmark":"Main site","Frequency":"146.9400","Input Freq":"146.3400",
                   "State ID":"09","Rptr ID":41,"PL":"100.0","TSQ":"123.0","FM Analog":"Yes"},
                  {"Callsign":"W1AW","Nearest City":"Newington","State":"Connecticut",
                   "Landmark":"North site","Frequency":"442.5000","Input Freq":"447.5000",
                   "State ID":"09","Rptr ID":"42","PL":"88.5","FM Analog":"Yes"},
                  {"Callsign":"W1AW","Frequency":"443.0000","FM Analog":"No"},
                  {"Callsign":"W1AWX","Frequency":"146.5000","FM Analog":"Yes"}
                ]}
                """)
        }

        let results = try await service().searchByCallsign("W1AW")
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.map(\.location), ["Newington, Connecticut", "Newington, Connecticut"])
        XCTAssertEqual(results.map(\.siteName), ["Main site", "North site"])
        XCTAssertEqual(results.map(\.frequencyMHz), [146.94, 442.5])
        XCTAssertEqual(results.map(\.inputFreqMHz), [146.34, 447.5])
        XCTAssertEqual(results.map(\.subAudio), [.frequency(100), .frequency(88.5)])
        XCTAssertEqual(results.map(\.receiveTone), [.frequency(123), nil])
        XCTAssertEqual(results[0].attributionURL.absoluteString,
                       "https://www.repeaterbook.com/repeaters/details.php?state_id=09&ID=41")
        XCTAssertNotEqual(results[0].attributionURL, results[1].attributionURL)
    }

    func testWildcardAndQueryFragmentsAreRejectedBeforeNetworkUse() async {
        let service = service()
        MockRepeaterBookProtocol.requestHandler = { _ in
            XCTFail("Only one complete callsign may be sent")
            throw URLError(.badServerResponse)
        }

        for value in ["", "%", "W1AW%", "W1AW&city=Hartford", "W1AW\nK1ABC", "W1AW_MAIN", "K6BJ VHF"] {
            do {
                _ = try await service.searchByCallsign(value)
                XCTFail("Expected invalid callsign error")
            } catch {
                XCTAssertEqual(error as? RepeaterBookError, .invalidCallsign)
            }
        }
    }

    func testMissingAndServerTokensAreRejectedBeforeNetworkUse() async {
        MockRepeaterBookProtocol.requestHandler = { _ in
            XCTFail("A request must carry an individual app-bound token")
            throw URLError(.badServerResponse)
        }

        for token in [nil, " ", "app_mock"] as [String?] {
            do {
                _ = try await service(token: token).searchByCallsign("W1AW")
                XCTFail("Expected missing personal token error")
            } catch {
                XCTAssertEqual(error as? RepeaterBookError, .missingAPIToken)
            }
        }
    }

    func testRedirectDelegateDoesNotForwardAuthentication() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://www.repeaterbook.com/api/export.php"))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: endpoint)
        defer { session.invalidateAndCancel() }

        for destination in ["https://www.repeaterbook.com/api/other.php", "https://example.com/other.php"] {
            let response = try XCTUnwrap(HTTPURLResponse(url: endpoint, statusCode: 302, httpVersion: nil,
                                                        headerFields: ["Location": destination]))
            var proposed = URLRequest(url: try XCTUnwrap(URL(string: destination)))
            proposed.setValue("rbuapp_test_token", forHTTPHeaderField: "X-RB-App-Token")
            let stopped = expectation(description: "Redirect stopped")
            RepeaterBookRedirectPolicy().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                                     newRequest: proposed) { request in
                XCTAssertNil(request)
                stopped.fulfill()
            }
            wait(for: [stopped], timeout: 1)
        }
    }

    func testRedirectResponsesAreReportedAsRefused() async {
        for destination in ["https://www.repeaterbook.com/api/other.php", "https://example.com/other.php"] {
            MockRepeaterBookProtocol.requestHandler = { request in
                XCTAssertEqual(request.url?.host, "www.repeaterbook.com")
                XCTAssertEqual(request.url?.path, "/api/export.php")
                return try Self.reply(to: request, statusCode: 302, headers: ["Location": destination])
            }

            do {
                _ = try await service().searchByCallsign("W1AW")
                XCTFail("Expected the redirect to stop the lookup")
            } catch {
                XCTAssertEqual(error as? RepeaterBookError, .redirectRefused)
            }
        }
    }

    func testRateLimitStopsASecondLookupDuringRetryAfter() async {
        let service = service()
        MockRepeaterBookProtocol.requestHandler = { request in
            try Self.reply(to: request, statusCode: 429, headers: ["Retry-After": "120"])
        }

        do {
            _ = try await service.searchByCallsign("W1AW")
            XCTFail("Expected a rate limit")
        } catch {
            XCTAssertEqual(error as? RepeaterBookError, .rateLimited)
        }

        MockRepeaterBookProtocol.requestHandler = { _ in
            XCTFail("The client must wait for Retry-After before contacting RepeaterBook again")
            throw URLError(.badServerResponse)
        }
        do {
            _ = try await service.searchByCallsign("K1ABC")
            XCTFail("Expected the local cooldown to stop the lookup")
        } catch {
            XCTAssertEqual(error as? RepeaterBookError, .rateLimited)
        }
    }

    func testAuthorizationFailureDoesNotEchoTheResponseBody() async {
        MockRepeaterBookProtocol.requestHandler = { request in
            try Self.reply(to: request, statusCode: 401, body: #"{"message":"rbuapp_test_token"}"#)
        }

        do {
            _ = try await service().searchByCallsign("W1AW")
            XCTFail("Expected an authorization failure")
        } catch {
            XCTAssertEqual(error as? RepeaterBookError, .apiError(statusCode: 401))
            XCTAssertFalse(error.localizedDescription.contains("rbuapp_test_token"))
        }
    }

    private func service(token: String? = "rbuapp_test_token") -> RepeaterBookService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockRepeaterBookProtocol.self]
        return RepeaterBookService(configuration: configuration, tokenProvider: { token })
    }

    private static func reply(
        to request: URLRequest, statusCode: Int = 200, headers: [String: String]? = nil, body: String = ""
    ) throws -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: statusCode, httpVersion: nil, headerFields: headers
        )
        return (try XCTUnwrap(response), Data(body.utf8))
    }
}

private final class MockRepeaterBookProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
