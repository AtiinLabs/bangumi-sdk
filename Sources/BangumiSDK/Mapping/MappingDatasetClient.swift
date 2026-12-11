import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct MappingPrimaryEndpoint: Sendable {
    public let url: URL
    public let revision: String

    /// The caller binds a custom HTTPS endpoint to this revision.
    public init(url: URL, revision: String) throws {
        try validateDatasetURL(url)
        _ = try MappingProvenance(source: .bangumiData, revision: revision)
        self.url = url
        self.revision = revision
    }

    public static func release(_ version: String = "0.3.239") throws -> MappingPrimaryEndpoint {
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3, components.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
                && (part.count == 1 || part.first != "0")
        }), let url = URL(string: "https://unpkg.com/bangumi-data@\(version)/dist/data.json") else {
            throw MappingDataError.invalidVersion
        }
        return try MappingPrimaryEndpoint(url: url, revision: version)
    }
}

/// All component URLs must identify the same immutable revision. Mutable Pages URLs cannot
/// establish that guarantee: use a Git commit or the revision-bound payload loader instead.
public struct MappingAggregateEndpoints: Sendable {
    public let revision: String
    public let compact: URL
    public let conflicts: URL
    public let records: URL?
    public let reverse: URL?

    /// Custom endpoint injection is a caller assertion of revision binding, not digest verification.
    public init(revisionBoundTo revision: String, compact: URL, conflicts: URL,
                records: URL? = nil, reverse: URL? = nil) throws {
        _ = try MappingProvenance(source: .aggregate, revision: revision)
        for url in [compact, conflicts] + [records, reverse].compactMap({ $0 }) {
            try validateDatasetURL(url)
        }
        self.revision = revision
        self.compact = compact
        self.conflicts = conflicts
        self.records = records
        self.reverse = reverse
    }

    public static func githubCommit(_ commit: String, includeRecords: Bool = false,
                                    includeReverse: Bool = false) throws -> MappingAggregateEndpoints {
        guard commit.utf8.count == 40, commit.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { throw MappingDataError.invalidRevision }
        let base = "https://raw.githubusercontent.com/LinkPass888/bangumi-mal/\(commit)/data/"
        // The base contains only the fixed HTTPS origin and a validated full commit identifier.
        guard let compact = URL(string: base + "bangumi-mal.min.json"),
              let conflicts = URL(string: base + "conflicts.json"),
              let records = URL(string: base + "bangumi-mal.records.json"),
              let reverse = URL(string: base + "mal-bangumi.json") else {
            throw MappingDataError.invalidEndpoint
        }
        return try MappingAggregateEndpoints(revisionBoundTo: commit, compact: compact, conflicts: conflicts,
            records: includeRecords ? records : nil, reverse: includeReverse ? reverse : nil)
    }
}

/// Caller-provided bytes whose components have already been bound to one revision together.
public struct MappingAggregatePayload: Sendable {
    public let revision: String
    public let compact: Data
    public let conflicts: Data
    public let records: Data?
    public let reverse: Data?

    public init(revision: String, compact: Data, conflicts: Data, records: Data? = nil, reverse: Data? = nil) throws {
        _ = try MappingProvenance(source: .aggregate, revision: revision)
        self.revision = revision
        self.compact = compact
        self.conflicts = conflicts
        self.records = records
        self.reverse = reverse
    }
}

/// Fetches complete datasets without owning a cache, snapshot, account, or refresh state.
public struct MappingDatasetClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public typealias RevisionBoundLoader = @Sendable (String) async throws -> MappingAggregatePayload

    private let transport: Transport
    /// Maximum accepted size of each component, checked after transport returns its Data.
    public let maximumComponentBytes: Int

    public init(maximumComponentBytes: Int = 64 * 1_024 * 1_024, transport: Transport? = nil) throws {
        guard maximumComponentBytes > 0 else { throw MappingDataError.invalidByteLimit }
        self.maximumComponentBytes = maximumComponentBytes
        self.transport = transport ?? Self.ephemeralTransport
    }

    public func loadPrimary(version: String = "0.3.239") async throws -> MappingDataset {
        try await loadPrimary(from: MappingPrimaryEndpoint.release(version))
    }

    public func loadPrimary(from endpoint: MappingPrimaryEndpoint) async throws -> MappingDataset {
        let data = try await fetch(endpoint.url)
        let dataset = try MappingDataset.decodePrimary(data, revision: endpoint.revision)
        try Task.checkCancellation()
        return dataset
    }

    /// No mutable default aggregate endpoint: every request is bound to the supplied full commit.
    public func loadAggregate(gitCommit: String, includeRecords: Bool = false,
                              includeReverse: Bool = false) async throws -> MappingDataset {
        try await loadAggregate(from: MappingAggregateEndpoints.githubCommit(gitCommit,
            includeRecords: includeRecords, includeReverse: includeReverse))
    }

    public func loadAggregate(from endpoints: MappingAggregateEndpoints) async throws -> MappingDataset {
        // Nothing is published until every required component has succeeded and decoded.
        let compact = try await fetch(endpoints.compact)
        let conflicts = try await fetch(endpoints.conflicts)
        let records: Data?
        if let url = endpoints.records { records = try await fetch(url) } else { records = nil }
        let reverse: Data?
        if let url = endpoints.reverse { reverse = try await fetch(url) } else { reverse = nil }
        return try decode(MappingAggregatePayload(revision: endpoints.revision,
            compact: compact, conflicts: conflicts, records: records, reverse: reverse))
    }

    /// Use for a caller's transactional/revision-bound storage rather than treating mutable
    /// independently fetched URLs as a consistent remote repository snapshot.
    public func loadAggregate(revision: String, using loader: RevisionBoundLoader) async throws -> MappingDataset {
        _ = try MappingProvenance(source: .aggregate, revision: revision)
        try Task.checkCancellation()
        let payload = try await loader(revision)
        try Task.checkCancellation()
        guard payload.revision == revision else { throw MappingDataError.inconsistentRevision }
        return try decode(payload)
    }

    private func decode(_ payload: MappingAggregatePayload) throws -> MappingDataset {
        try Task.checkCancellation()
        for data in [payload.compact, payload.conflicts] + [payload.records, payload.reverse].compactMap({ $0 }) {
            guard data.count <= maximumComponentBytes else { throw MappingDataError.responseTooLarge }
        }
        let dataset = try MappingDataset.decodeAggregate(compact: payload.compact, conflicts: payload.conflicts,
            revision: payload.revision, records: payload.records, reverse: payload.reverse)
        try Task.checkCancellation()
        return dataset
    }

    private func fetch(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode) else { throw MappingDataError.httpStatus(response.statusCode) }
        guard response.url == url else { throw MappingDataError.invalidHTTPResponse }
        guard data.count <= maximumComponentBytes else { throw MappingDataError.responseTooLarge }
        return data
    }

    private static let ephemeralTransport: Transport = { request in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: DatasetRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw MappingDataError.invalidHTTPResponse }
        return (data, response)
    }
}

private func validateDatasetURL(_ url: URL) throws {
    guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil, url.fragment == nil else {
        throw MappingDataError.invalidEndpoint
    }
}

private final class DatasetRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
