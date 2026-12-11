/// An immutable, indexed view of direct dataset assertions. It is not a tracker-write authority.
public struct MappingSnapshot: Sendable {
    private let datasets: [MappingSource: MappingDataset]
    private let index: [Lookup: MappingResolution]

    public init(datasets: [MappingDataset] = []) throws {
        var sources: [MappingSource: MappingDataset] = [:]
        for dataset in datasets {
            guard sources.updateValue(dataset, forKey: dataset.provenance.source) == nil else {
                throw MappingDataError.duplicateSource
            }
        }
        self.init(sources: sources)
    }

    private init(sources: [MappingSource: MappingDataset]) {
        datasets = sources
        var assertions: [Lookup: [MappingEvidence]] = [:]
        for source in [MappingSource.bangumiData, .aggregate] {
            guard let dataset = sources[source] else { continue }
            for evidence in dataset.evidence {
                assertions[Lookup(subject: evidence.subject, target: evidence.target), default: []].append(evidence)
            }
        }
        index = assertions.mapValues(Self.resolution)
    }

    public var provenances: [MappingProvenance] {
        [MappingSource.bangumiData, .aggregate].compactMap { datasets[$0]?.provenance }
    }

    /// Replaces one complete source, never unions two revisions of that source.
    /// Owners doing concurrent refreshes should apply this to their latest retained snapshot.
    public func replacing(_ dataset: MappingDataset) -> MappingSnapshot {
        var sources = datasets
        sources[dataset.provenance.source] = dataset
        return MappingSnapshot(sources: sources)
    }

    public func removing(_ source: MappingSource) -> MappingSnapshot {
        var sources = datasets
        sources.removeValue(forKey: source)
        return MappingSnapshot(sources: sources)
    }

    /// Expected constant-time lookup; no transitive closure, title inference, or reverse uniqueness.
    public func resolve(_ subject: CatalogSubjectID, to target: Catalog) -> MappingResolution {
        index[Lookup(subject: subject, target: target)] ?? .unavailable
    }

    private static func resolution(_ evidence: [MappingEvidence]) -> MappingResolution {
        var candidates: Set<CatalogSubjectID> = []
        var explicitNull = false
        var conflict = false
        for assertion in evidence {
            candidates.formUnion(assertion.candidates)
            explicitNull = explicitNull || assertion.assertion == .knownUnmapped
            conflict = conflict || assertion.assertion == .conflict
        }
        // Positive edges are not exhaustive alternatives: additions can legitimately make
        // reverse lookups many-to-many. Only an explicit conflict or a documented negative
        // assertion contradicting a positive edge is classified as conflict.
        conflict = conflict || (explicitNull && !candidates.isEmpty)
        let ordered = candidates.sorted { $0.value < $1.value }
        if conflict { return .conflict(candidates: ordered, evidence: evidence) }
        if ordered.count == 1 { return .unique(mappedID: ordered[0], evidence: evidence) }
        if ordered.count > 1 { return .ambiguous(candidates: ordered, evidence: evidence) }
        if explicitNull { return .knownUnmapped(evidence: evidence) }
        return .unavailable
    }
}

private struct Lookup: Hashable, Sendable {
    let subject: CatalogSubjectID
    let target: Catalog
}
