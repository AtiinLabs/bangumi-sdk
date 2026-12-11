import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BangumiSubjectType: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let book = Self(rawValue: 1)
    public static let anime = Self(rawValue: 2)
}

public struct BangumiCollectionState: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let wish = Self(rawValue: 1)
    public static let done = Self(rawValue: 2)
    public static let doing = Self(rawValue: 3)
    public static let onHold = Self(rawValue: 4)
    public static let dropped = Self(rawValue: 5)
}

public struct BangumiEpisodeCollectionType: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let unread = Self(rawValue: 0)
    public static let wish = Self(rawValue: 1)
    public static let watched = Self(rawValue: 2)
    public static let dropped = Self(rawValue: 3)
}

public struct BangumiUser: Decodable, Sendable, Equatable {
    public let id: Int
    public let username: String
    public let nickname: String

    private enum CodingKeys: String, CodingKey {
        case id, username, nickname
    }
}

public struct BangumiSubjectImages: Decodable, Sendable, Equatable {
    public let medium: URL?
    public let large: URL?

    private enum CodingKeys: String, CodingKey {
        case medium, large
    }
}

public struct BangumiSubject: Decodable, Sendable, Equatable {
    public let id: Int
    public let type: BangumiSubjectType
    public let name: String
    public let nameCN: String
    public let episodes: Int
    public let totalEpisodes: Int
    public let images: BangumiSubjectImages

    private enum CodingKeys: String, CodingKey {
        case id, type, name, images
        case episodes = "eps"
        case nameCN = "name_cn"
        case totalEpisodes = "total_episodes"
    }

}

public struct BangumiPage<Item: Decodable & Sendable>: Decodable, Sendable {
    public let data: [Item]
    public let total: Int
    public let limit: Int
    public let offset: Int

    private enum CodingKeys: String, CodingKey {
        case data, total, limit, offset
    }
}

public struct BangumiCollection: Decodable, Sendable, Equatable {
    public let subjectID: Int
    public let subjectType: BangumiSubjectType
    public let state: BangumiCollectionState
    public let episodeProgress: Int

    private enum CodingKeys: String, CodingKey {
        case subjectID = "subject_id"
        case subjectType = "subject_type"
        case state = "type"
        case episodeProgress = "ep_status"
    }
}

public struct BangumiEpisode: Decodable, Sendable, Equatable {
    public let id: Int
    public let subjectID: Int?
    public let type: Int
    public let sort: Double
    public let episodeNumber: Double?
    public let name: String
    public let nameCN: String
    public let duration: String

    private enum CodingKeys: String, CodingKey {
        case id, type, sort, name, duration
        case subjectID = "subject_id"
        case episodeNumber = "ep"
        case nameCN = "name_cn"
    }
}

public struct BangumiEpisodeCollection: Decodable, Sendable, Equatable {
    public let episode: BangumiEpisode
    public let type: BangumiEpisodeCollectionType

    private enum CodingKeys: String, CodingKey {
        case episode, type
    }
}

public enum BangumiAPIError: Error, Sendable, Equatable {
    case invalidUserAgent
    case invalidInput
    case tokenProviderFailed
    case invalidAccessToken
    case transportFailure
    case mutationOutcomeUnknown
    case invalidResponse
    case malformedResponse
    case collectionUnavailable
    case unexpectedStatus(Int)
    case httpStatus(Int)
}

final class BangumiRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard
            let url = request.url,
            url.scheme?.lowercased() == "https",
            url.host?.lowercased() == "api.bgm.tv",
            url.port == nil || url.port == 443,
            url.user == nil,
            url.password == nil
        else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private final class BangumiSessionOwner: Sendable {
    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: BangumiRedirectPolicy(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }
}

public struct BangumiClient: Sendable {
    public typealias AccessTokenProvider = @Sendable () async throws -> String?
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let userAgent: String
    private let accessToken: AccessTokenProvider
    private let transport: Transport?
    private let session: BangumiSessionOwner?

    public init(
        userAgent: String,
        accessToken: @escaping AccessTokenProvider = { nil },
        transport: Transport? = nil
    ) throws {
        guard
            !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !userAgent.contains("\r"),
            !userAgent.contains("\n")
        else {
            throw BangumiAPIError.invalidUserAgent
        }

        self.userAgent = userAgent
        self.accessToken = accessToken
        self.transport = transport

        if transport == nil {
            self.session = BangumiSessionOwner()
        } else {
            self.session = nil
        }
    }

    public func currentUser() async throws -> BangumiUser {
        try await get("/v0/me")
    }

    public func searchSubjects(
        query: String,
        type: BangumiSubjectType,
        limit: Int = 20,
        offset: Int = 0
    ) async throws -> BangumiPage<BangumiSubject> {
        guard !query.isEmpty, limit > 0, offset >= 0 else {
            throw BangumiAPIError.invalidInput
        }
        let url = try makeURL(path: "/v0/search/subjects", queryItems: [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ])
        let body: [String: Any] = [
            "keyword": query,
            "filter": ["type": [type.rawValue]]
        ]
        return try await decodePage(from: url, method: "POST", body: body)
    }

    public func subject(id: Int) async throws -> BangumiSubject {
        guard id > 0 else { throw BangumiAPIError.invalidInput }
        return try await get("/v0/subjects/\(id)")
    }

    public func collection(username: String, subjectID: Int) async throws -> BangumiCollection {
        guard subjectID > 0, !username.isEmpty else { throw BangumiAPIError.invalidInput }
        let escapedUsername = try encodePathComponent(username)
        let url = try makeURL(path: "/v0/users/\(escapedUsername)/collections/\(subjectID)")
        let (data, response) = try await send(url: url, method: "GET", body: nil, requiresToken: false, mutation: false)
        if response.statusCode == 404 { throw BangumiAPIError.collectionUnavailable }
        guard response.statusCode == 200 else { throw BangumiAPIError.httpStatus(response.statusCode) }
        return try decode(BangumiCollection.self, from: data)
    }

    public func collectionEpisodes(
        subjectID: Int,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> BangumiPage<BangumiEpisodeCollection> {
        guard subjectID > 0, (1...1000).contains(limit), offset >= 0 else { throw BangumiAPIError.invalidInput }
        let url = try makeURL(path: "/v0/users/-/collections/\(subjectID)/episodes", queryItems: [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset))
        ])
        return try await decodePage(from: url, method: "GET", body: nil)
    }

    public func updateBookProgress(subjectID: Int, progress: Int) async throws {
        guard subjectID > 0, progress >= 0 else { throw BangumiAPIError.invalidInput }
        try await patchCollection(subjectID: subjectID, body: ["ep_status": progress])
    }

    public func markEpisodesWatched(subjectID: Int, episodeIDs: [Int]) async throws {
        guard
            subjectID > 0,
            !episodeIDs.isEmpty,
            episodeIDs.allSatisfy({ $0 > 0 }),
            Set(episodeIDs).count == episodeIDs.count
        else {
            throw BangumiAPIError.invalidInput
        }
        try await patch(
            path: "/v0/users/-/collections/\(subjectID)/episodes",
            body: ["episode_id": episodeIDs, "type": BangumiEpisodeCollectionType.watched.rawValue],
            requiresToken: true
        )
    }

    public func updateCollectionState(subjectID: Int, state: BangumiCollectionState) async throws {
        guard subjectID > 0, (1...5).contains(state.rawValue) else { throw BangumiAPIError.invalidInput }
        try await patchCollection(subjectID: subjectID, body: ["type": state.rawValue])
    }

    private func patchCollection(subjectID: Int, body: [String: Int]) async throws {
        try await patch(path: "/v0/users/-/collections/\(subjectID)", body: body, requiresToken: true)
    }

    private func get<Response: Decodable & Sendable>(_ path: String) async throws -> Response {
        let url = try makeURL(path: path)
        let (data, response) = try await send(url: url, method: "GET", body: nil, requiresToken: false, mutation: false)
        guard response.statusCode == 200 else { throw BangumiAPIError.httpStatus(response.statusCode) }
        return try decode(Response.self, from: data)
    }

    private func decodePage<Item: Decodable & Sendable>(
        from url: URL,
        method: String,
        body: Any?
    ) async throws -> BangumiPage<Item> {
        let (data, response) = try await send(url: url, method: method, body: body, requiresToken: false, mutation: false)
        guard response.statusCode == 200 else { throw BangumiAPIError.httpStatus(response.statusCode) }
        return try decode(BangumiPage<Item>.self, from: data)
    }

    private func patch(path: String, body: Any, requiresToken: Bool) async throws {
        let url = try makeURL(path: path)
        let (_, response) = try await send(url: url, method: "PATCH", body: body, requiresToken: requiresToken, mutation: true)
        guard response.statusCode == 204 else { throw BangumiAPIError.unexpectedStatus(response.statusCode) }
    }

    private func send(
        url: URL,
        method: String,
        body: Any?,
        requiresToken: Bool,
        mutation: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            } catch {
                throw BangumiAPIError.invalidInput
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let token: String?
        do {
            token = try await accessToken()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw BangumiAPIError.tokenProviderFailed
        }
        if requiresToken && (token?.isEmpty ?? true) {
            throw BangumiAPIError.invalidAccessToken
        }
        if let token {
            guard
                !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !token.contains("\r"),
                !token.contains("\n")
            else {
                throw BangumiAPIError.invalidAccessToken
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        try Task.checkCancellation()

        do {
            let (data, response): (Data, HTTPURLResponse)
            if let transport {
                (data, response) = try await transport(request)
            } else if let session {
                let (receivedData, receivedResponse) = try await session.session.data(for: request)
                guard let httpResponse = receivedResponse as? HTTPURLResponse else {
                    throw BangumiAPIError.invalidResponse
                }
                data = receivedData
                response = httpResponse
            } else {
                throw BangumiAPIError.invalidResponse
            }
            try Task.checkCancellation()
            return (data, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw mutation ? BangumiAPIError.mutationOutcomeUnknown : BangumiAPIError.transportFailure
        }
    }

    private func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw BangumiAPIError.malformedResponse
        }
    }

    private func makeURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: "https://api.bgm.tv\(path)") else {
            throw BangumiAPIError.invalidInput
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else { throw BangumiAPIError.invalidInput }
        return url
    }

    private func encodePathComponent(_ value: String) throws -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw BangumiAPIError.invalidInput
        }
        return encoded
    }
}
