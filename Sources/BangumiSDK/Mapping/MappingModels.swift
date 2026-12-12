import Foundation

/// Catalog namespaces are distinct even when their numeric identifiers happen to match.
public enum Catalog: String, CaseIterable, Hashable, Sendable, Codable {
    case bangumi
    case myAnimeList
    case aniList
}

public enum MappingDataError: Error, Equatable, Sendable {
    case invalidSubjectID
    case invalidRevision
    case invalidVersion
    case invalidEndpoint
    case invalidByteLimit
    case invalidSource
    case duplicateSource
    case invalidHTTPResponse
    case httpStatus(Int)
    case responseTooLarge
    case inconsistentRevision
}

public struct CatalogSubjectID: Hashable, Sendable, Codable {
    public let catalog: Catalog
    public let value: Int

    public init(catalog: Catalog, value: Int) throws {
        guard value > 0 else { throw MappingDataError.invalidSubjectID }
        self.catalog = catalog
        self.value = value
    }

    /// String IDs must be canonical positive decimal integers: no signs, padding, or whitespace.
    public init(catalog: Catalog, decimal: String) throws {
        guard let first = decimal.utf8.first, (49...57).contains(first),
              decimal.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(decimal) else { throw MappingDataError.invalidSubjectID }
        try self.init(catalog: catalog, value: value)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(catalog: values.decode(Catalog.self, forKey: .catalog),
                      value: values.decode(Int.self, forKey: .value))
    }

    private enum CodingKeys: String, CodingKey { case catalog, value }
}

public enum MappingSource: String, Hashable, Sendable, Codable {
    case bangumiData
    /// Supplementary aggregation includes bangumi-data; it is not an independent vote.
    case aggregate
}

public struct MappingAttribution: Hashable, Sendable {
    public let name: String
    public let projectURL: String
    public let license: String
    public let licenseURL: String

    public init(name: String, projectURL: String, license: String, licenseURL: String) {
        self.name = name
        self.projectURL = projectURL
        self.license = license
        self.licenseURL = licenseURL
    }
}

/// Dataset attribution is independent of the MIT license covering this SDK's source.
public enum MappingDatasetMetadata {
    public static let bangumiData = MappingAttribution(
        name: "bangumi-data contributors", projectURL: "https://github.com/bangumi-data/bangumi-data",
        license: "CC BY 4.0", licenseURL: "https://creativecommons.org/licenses/by/4.0/")
    public static let bangumiExtLinker = MappingAttribution(
        name: "BangumiExtLinker contributors", projectURL: "https://github.com/Rhilip/BangumiExtLinker",
        license: "CC BY 4.0", licenseURL: "https://creativecommons.org/licenses/by/4.0/")
    public static let aggregate = MappingAttribution(
        name: "LinkPass888 (bangumi-mal aggregate)", projectURL: "https://linkpass888.github.io/bangumi-mal/",
        license: "CC BY 4.0", licenseURL: "https://creativecommons.org/licenses/by/4.0/")
    public static let allAttributions = [bangumiData, bangumiExtLinker, aggregate]
}

public struct MappingProvenance: Hashable, Sendable {
    public let source: MappingSource
    /// Caller-declared dataset revision, not a cryptographic verification claim.
    public let revision: String
    public let attributions: [MappingAttribution]

    public init(source: MappingSource, revision: String) throws {
        guard !revision.isEmpty, revision == revision.trimmingCharacters(in: .whitespacesAndNewlines),
              !revision.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw MappingDataError.invalidRevision }
        self.source = source
        self.revision = revision
        self.attributions = source == .bangumiData
            ? [MappingDatasetMetadata.bangumiData] : MappingDatasetMetadata.allAttributions
    }
}

public enum MappingComponent: String, Hashable, Sendable {
    case primary
    case compact
    case conflicts
    case records
    case reverse
}

public enum MappingAssertion: String, Hashable, Sendable {
    case linked
    case knownUnmapped
    case conflict
}

/// A direct assertion from a dataset component. Missing fields never produce negative evidence.
public struct MappingEvidence: Hashable, Sendable {
    public let provenance: MappingProvenance
    public let component: MappingComponent
    public let subject: CatalogSubjectID
    public let target: Catalog
    public let candidates: [CatalogSubjectID]
    public let assertion: MappingAssertion
    /// Original labels supplied by the data, not additional independent sources.
    public let upstreamLabels: [String]

    init(provenance: MappingProvenance, component: MappingComponent, subject: CatalogSubjectID,
         target: Catalog, candidates: [CatalogSubjectID], assertion: MappingAssertion = .linked,
         upstreamLabels: [String] = []) {
        self.provenance = provenance
        self.component = component
        self.subject = subject
        self.target = target
        self.candidates = candidates
        self.assertion = assertion
        self.upstreamLabels = upstreamLabels
    }
}

public enum MappingResolution: Equatable, Sendable {
    case unique(mappedID: CatalogSubjectID, evidence: [MappingEvidence])
    case ambiguous(candidates: [CatalogSubjectID], evidence: [MappingEvidence])
    case conflict(candidates: [CatalogSubjectID], evidence: [MappingEvidence])
    case knownUnmapped(evidence: [MappingEvidence])
    case unavailable
}
