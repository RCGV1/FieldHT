import Foundation

struct RepeaterResult: Decodable {
    let frequency: String?
    let inputFreq: String?
    let pl: String?
    let tsq: String?
    let callsign: String?
    let nearestCity: String?
    let landmark: String?
    let state: String?
    let analog: String?
    private let stateID: ListingIdentifier?
    private let repeaterID: ListingIdentifier?

    private struct ListingIdentifier: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let value = try? container.decode(String.self) {
                self.value = value
            } else {
                value = String(try container.decode(Int.self))
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case frequency = "Frequency"
        case inputFreq = "Input Freq"
        case pl = "PL"
        case tsq = "TSQ"
        case callsign = "Callsign"
        case nearestCity = "Nearest City"
        case landmark = "Landmark"
        case state = "State"
        case analog = "FM Analog"
        case stateID = "State ID"
        case repeaterID = "Rptr ID"
    }

    var frequencyMHz: Double? { Self.frequencyMHz(frequency) }
    var inputFreqMHz: Double? { Self.frequencyMHz(inputFreq) }
    var subAudio: SubAudio? { Self.ctcss(pl) }
    var receiveTone: SubAudio? { Self.ctcss(tsq) }

    var location: String {
        [nearestCity, state].compactMap(Self.nonempty).joined(separator: ", ")
    }

    var siteName: String? { Self.nonempty(landmark) }

    var attributionURL: URL { detailsURL ?? ChirpChannelImporter.repeaterBookURL }

    var detailsURL: URL? {
        guard let stateID = Self.nonempty(stateID?.value),
              let repeaterID = Self.nonempty(repeaterID?.value) else { return nil }

        var components = URLComponents(string: "https://www.repeaterbook.com/repeaters/details.php")!
        components.queryItems = [
            URLQueryItem(name: "state_id", value: stateID),
            URLQueryItem(name: "ID", value: repeaterID)
        ]
        return components.url
    }

    private nonisolated static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func frequencyMHz(_ value: String?) -> Double? {
        guard let value = nonempty(value), let mhz = Double(value), ChannelPlan.isRadioFrequency(mhz) else { return nil }
        return mhz
    }

    private static func ctcss(_ value: String?) -> SubAudio? {
        guard let value = nonempty(value), let hz = Double(value), (67...254.1).contains(hz) else { return nil }
        return .frequency(hz)
    }
}

final class RepeaterBookService {
    static let shared = RepeaterBookService()

    // Keep this literal in sync with the User-Agent registered with RepeaterBook.
    private static let registeredUserAgent = "FieldHT/1.32 (+https://github.com/RCGV1/FieldHT; benjaminfaer@gmail.com)"
    private static let endpoint = URL(string: "https://www.repeaterbook.com/api/export.php")!

    private let session: URLSession
    private let tokenProvider: () -> String?
    private var retryAfter: Date?

    init(
        configuration: URLSessionConfiguration = .ephemeral,
        tokenProvider: (() -> String?)? = nil
    ) {
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: RepeaterBookRedirectPolicy(), delegateQueue: nil)
        self.tokenProvider = tokenProvider ?? { RepeaterBookCredential.load() }
    }

    nonisolated static func normalizedCallsign(_ text: String) -> String? {
        let callsign = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard callsign.range(of: #"^[A-Z0-9]{1,3}[0-9][A-Z]{1,4}$"#, options: .regularExpression) != nil else { return nil }
        return callsign
    }

    nonisolated static func callsign(inChannelName name: String) -> String? {
        let words = name.split { $0.isWhitespace || $0 == "_" || $0 == "-" }
        let callsigns = Set(words.compactMap { normalizedCallsign(String($0)) })
        return callsigns.count == 1 ? callsigns.first : nil
    }

    var canLookup: Bool { token != nil }

    func searchByCallsign(_ text: String) async throws -> [RepeaterResult] {
        guard let callsign = Self.normalizedCallsign(text) else { throw RepeaterBookError.invalidCallsign }
        guard let token else { throw RepeaterBookError.missingAPIToken }
        if let retryAfter, retryAfter > .now { throw RepeaterBookError.rateLimited }

        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "callsign", value: callsign),
            URLQueryItem(name: "mode", value: "analog")
        ]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(Self.registeredUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(token, forHTTPHeaderField: "X-RB-App-Token")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw RepeaterBookError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            let response = try JSONDecoder().decode(RepeaterBookResponse.self, from: data)
            return (response.results ?? []).filter {
                $0.callsign.flatMap(Self.normalizedCallsign) == callsign &&
                $0.analog?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("No") != .orderedSame
            }
        case 300..<400:
            throw RepeaterBookError.redirectRefused
        case 429:
            retryAfter = Self.nextLookupDate(http.value(forHTTPHeaderField: "Retry-After"))
            throw RepeaterBookError.rateLimited
        default:
            // Server response bodies can contain request details. Show only the status.
            throw RepeaterBookError.apiError(statusCode: http.statusCode)
        }
    }

    private var token: String? {
        RepeaterBookCredential.normalized(tokenProvider())
    }

    private static func nextLookupDate(_ header: String?) -> Date {
        let now = Date()
        if let header {
            if let seconds = Double(header), seconds.isFinite, seconds > 0 { return now.addingTimeInterval(seconds) }
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(secondsFromGMT: 0)
            parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let date = parser.date(from: header), date > now { return date }
        }
        return now.addingTimeInterval(60)
    }
}

final class RepeaterBookRedirectPolicy: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct RepeaterBookResponse: Decodable {
    let results: [RepeaterResult]?
}

enum RepeaterBookError: Error, Equatable, LocalizedError {
    case missingAPIToken
    case invalidCallsign
    case invalidResponse
    case redirectRefused
    case rateLimited
    case apiError(statusCode: Int)

    var needsTokenReview: Bool {
        switch self {
        case .missingAPIToken, .apiError(401), .apiError(403): return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingAPIToken:
            return "Live lookup requires your own RepeaterBook token issued for FieldHT."
        case .invalidCallsign:
            return "Enter a complete amateur radio callsign."
        case .invalidResponse:
            return "RepeaterBook returned an invalid response."
        case .redirectRefused:
            return "RepeaterBook redirected the request. The lookup was stopped."
        case .rateLimited:
            return "RepeaterBook is limiting requests. Wait before trying again."
        case .apiError(401), .apiError(403):
            return "RepeaterBook denied access. Check that your token is active and issued for FieldHT."
        case .apiError(let statusCode):
            return "RepeaterBook declined the request (HTTP \(statusCode))."
        }
    }
}
