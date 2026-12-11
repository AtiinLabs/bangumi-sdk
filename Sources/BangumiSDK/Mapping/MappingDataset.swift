import Foundation

/// One fully decoded revision of one source. Construct before replacing a snapshot's source.
public struct MappingDataset: Sendable {
    public let provenance: MappingProvenance
    public let evidence: [MappingEvidence]

    private init(provenance: MappingProvenance, evidence: [MappingEvidence]) {
        self.provenance = provenance
        self.evidence = evidence
    }

    public static func decodePrimary(_ data: Data, revision: String) throws -> MappingDataset {
        let provenance = try MappingProvenance(source: .bangumiData, revision: revision)
        let document = try JSONDecoder().decode(PrimaryDocument.self, from: data)
        var evidence: [MappingEvidence] = []
        for item in document.items {
            var identifiers: [Catalog: Set<CatalogSubjectID>] = [:]
            for site in item.sites {
                let catalog: Catalog
                switch site.site {
                case "bangumi": catalog = .bangumi
                case "mal": catalog = .myAnimeList
                case "aniList": catalog = .aniList
                default: continue
                }
                let identifier = try CatalogSubjectID(catalog: catalog, decimal: site.id)
                identifiers[catalog, default: []].insert(identifier)
            }
            // Only links co-declared in this item are assertions. Never join across items.
            for catalog in Catalog.allCases {
                guard let subjects = identifiers[catalog] else { continue }
                for target in Catalog.allCases where target != catalog {
                    guard let candidates = identifiers[target] else { continue }
                    let ordered = candidates.sorted { $0.value < $1.value }
                    for subject in subjects.sorted(by: { $0.value < $1.value }) {
                        evidence.append(MappingEvidence(provenance: provenance, component: .primary,
                            subject: subject, target: target, candidates: ordered))
                    }
                }
            }
        }
        return MappingDataset(provenance: provenance, evidence: evidence)
    }

    /// Compact and conflicts are mandatory parts of the same caller-bound revision.
    /// Optional records/reverse must also belong to that revision. No partial result is returned.
    public static func decodeAggregate(compact: Data, conflicts: Data, revision: String,
                                       records: Data? = nil, reverse: Data? = nil) throws -> MappingDataset {
        let provenance = try MappingProvenance(source: .aggregate, revision: revision)
        let decoder = JSONDecoder()
        let forward = try decoder.decode([String: Int?].self, from: compact)
        let disagreements = try decoder.decode([ConflictRecord].self, from: conflicts)
        let details = try records.map { try decoder.decode([DetailedRecord].self, from: $0) }
        let backwards = try reverse.map { try decoder.decode([String: [Int]].self, from: $0) }
        var evidence: [MappingEvidence] = []

        func append(subject: CatalogSubjectID, candidates: [CatalogSubjectID], component: MappingComponent,
                    conflict: Bool = false, labels: [String] = []) {
            let target: Catalog = subject.catalog == .bangumi ? .myAnimeList : .bangumi
            let ordered = Set(candidates).sorted { $0.value < $1.value }
            evidence.append(MappingEvidence(provenance: provenance, component: component,
                subject: subject, target: target, candidates: ordered,
                assertion: conflict ? .conflict : (ordered.isEmpty ? .knownUnmapped : .linked),
                upstreamLabels: labels))
            for candidate in ordered {
                evidence.append(MappingEvidence(provenance: provenance, component: component,
                    subject: candidate, target: subject.catalog, candidates: [subject],
                    assertion: conflict ? .conflict : .linked, upstreamLabels: labels))
            }
        }

        for key in forward.keys.sorted() {
            let subject = try CatalogSubjectID(catalog: .bangumi, decimal: key)
            // Iterating a dictionary preserves an explicit null; a missing key never reaches here.
            let value = forward[key]!
            let candidates = try value.map { [try CatalogSubjectID(catalog: .myAnimeList, value: $0)] } ?? []
            append(subject: subject, candidates: candidates, component: .compact)
        }
        for record in disagreements {
            let subject = try CatalogSubjectID(catalog: .bangumi, value: record.bangumi_id)
            let chosen = try CatalogSubjectID(catalog: .myAnimeList, value: record.chosen.mal_id)
            let rejected = try CatalogSubjectID(catalog: .myAnimeList, value: record.rejected.mal_id)
            append(subject: subject, candidates: [chosen, rejected], component: .conflicts,
                   conflict: true, labels: [record.chosen.source, record.rejected.source])
        }
        if let details {
            for record in details {
                guard ["both", "extlinker", "bangumi-data"].contains(record.source) else {
                    throw MappingDataError.invalidSource
                }
                let subject = try CatalogSubjectID(catalog: .bangumi, value: record.bangumi_id)
                var candidates: [CatalogSubjectID] = []
                if case .value(let value) = record.malID {
                    candidates.append(try CatalogSubjectID(catalog: .myAnimeList, value: value))
                }
                if let alternate = record.alternate_mal_id {
                    candidates.append(try CatalogSubjectID(catalog: .myAnimeList, value: alternate))
                }
                if record.malID == .null && !candidates.isEmpty {
                    append(subject: subject, candidates: [], component: .records, labels: [record.source])
                }
                if record.malID != .missing || !candidates.isEmpty || record.conflict {
                    append(subject: subject, candidates: candidates, component: .records,
                           conflict: record.conflict || (record.malID == .null && !candidates.isEmpty),
                           labels: [record.source])
                }
            }
        }
        if let backwards {
            for key in backwards.keys.sorted() {
                let subject = try CatalogSubjectID(catalog: .myAnimeList, decimal: key)
                let candidates = try backwards[key]!.map { try CatalogSubjectID(catalog: .bangumi, value: $0) }
                append(subject: subject, candidates: candidates, component: .reverse)
            }
        }
        return MappingDataset(provenance: provenance, evidence: evidence)
    }
}

private struct PrimaryDocument: Decodable {
    let siteMeta: [String: SiteMetadata]
    let items: [PrimaryItem]
}

private struct SiteMetadata: Decodable {
    let title: String
    let urlTemplate: String
    let type: String
}

private struct PrimaryItem: Decodable {
    let title: String
    let titleTranslate: [String: [String]]
    let type: String
    let lang: String
    let begin: String
    let end: String
    let sites: [PrimarySite]
}

private struct PrimarySite: Decodable {
    let site: String
    let id: String
    let url: String?
}

private struct ConflictRecord: Decodable {
    let bangumi_id: Int
    let chosen: ConflictSide
    let rejected: ConflictSide
}

private struct ConflictSide: Decodable {
    let mal_id: Int
    let source: String
}

private enum DeclaredID: Equatable {
    case missing
    case null
    case value(Int)
}

private struct DetailedRecord: Decodable {
    let bangumi_id: Int
    let malID: DeclaredID
    let source: String
    let conflict: Bool
    let alternate_mal_id: Int?

    private enum CodingKeys: String, CodingKey {
        case bangumi_id, mal_id, source, conflict, alternate_mal_id
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bangumi_id = try values.decode(Int.self, forKey: .bangumi_id)
        source = try values.decode(String.self, forKey: .source)
        conflict = try values.decode(Bool.self, forKey: .conflict)
        alternate_mal_id = try values.decodeIfPresent(Int.self, forKey: .alternate_mal_id)
        if !values.contains(.mal_id) {
            malID = .missing
        } else if try values.decodeNil(forKey: .mal_id) {
            malID = .null
        } else {
            malID = .value(try values.decode(Int.self, forKey: .mal_id))
        }
    }
}
