import CVScoutCore
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why a site couldn't be read. The messages are shown on the Sources page.
enum SiteProblem: LocalizedError, Equatable {
    case failed(String)
    /// The site refuses requests for now, because it got too many.
    case busy
    /// The company has no board there, or not any more.
    case noSuchBoard(String)
    /// This Mac isn't connected, which says nothing about the site.
    case offline

    var errorDescription: String? {
        switch self {
        case .failed(let message), .noSuchBoard(let message): message
        case .busy: "The site is refusing requests because there were too many"
        case .offline: "This Mac isn't connected to the internet"
        }
    }
}

/// The finder's way to the web. Tests put a pretend one in its place.
public struct Web: Sendable {
    public struct Answer: Sendable {
        public var status: Int
        public var body: Data
        /// Where the answer came from in the end, after being sent on.
        public var url: URL?
        public var length: Int?

        public init(status: Int, body: Data = Data(), url: URL? = nil, length: Int? = nil) {
            (self.status, self.body, self.url, self.length) = (status, body, url, length)
        }

        var isError: Bool { status >= 400 }
    }

    let send: @Sendable (URLRequest) async throws -> Answer

    public init(send: @escaping @Sendable (URLRequest) async throws -> Answer) { self.send = send }

    /// The real one. It keeps no cookies and says nothing about the user.
    public static func live() -> Web {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (compatible; job-feed-reader/1.0)"]
        settings.httpShouldSetCookies = false
        settings.httpCookieAcceptPolicy = .never
        settings.urlCache = nil
        // However slowly a site answers, this is the most a request can take.
        settings.timeoutIntervalForResource = 180
        let session = URLSession(configuration: settings)
        return Web { request in
            let (body, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            return Answer(
                status: http?.statusCode ?? 0, body: body, url: response.url,
                length: http?.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init))
        }
    }

    /// Asks for an address. Only throws `SiteProblem`, or `CancellationError` when the finder has to stop.
    func ask(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval) async throws -> Answer {
        guard let url = URL(string: url) else { throw SiteProblem.failed("The site's address can't be opened") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        do {
            return try await send(request)
        } catch let error as URLError {
            try Task.checkCancellation()
            throw switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: SiteProblem.offline
            case .timedOut: SiteProblem.failed("The site took too long to answer")
            case .cannotFindHost, .dnsLookupFailed: SiteProblem.failed("There's no site at this address")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                .serverCertificateHasUnknownRoot:
                SiteProblem.failed("The site has no safe connection")
            default: SiteProblem.failed("Couldn't reach the site")
            }
        }
    }
}

extension String {
    /// Written so that it can be part of an address.
    func inAddress(keeping extra: String = "") -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-~")
        allowed.insert(charactersIn: extra)
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
