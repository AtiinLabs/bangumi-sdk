import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import BangumiSDK

final class MappingTests: XCTestCase, @unchecked Sendable {
    func testIDsRejectInvalidAndNoncanonicalValues() throws {
        for value in [0, -1, Int.min] {
            XCTAssertThrowsError(try CatalogSubjectID(catalog: .bangumi, value: value))
        }
        for value in ["", "0", "-1", "+1", "01", " 1", "1 ", "1.0", "١", String(repeating: "9", count: 100)] {
            XCTAssertThrowsError(try CatalogSubjectID(catalog: .bangumi, decimal: value), value)
        }
        XCTAssertEqual(try id(.bangumi, 1), try CatalogSubjectID(catalog: .bangumi, decimal: "1"))
        XCTAssertNotEqual(try id(.bangumi, 1), try id(.myAnimeList, 1))
        XCTAssertThrowsError(try JSONDecoder().decode(CatalogSubjectID.self,
            from: bytes(#"{"catalog":"bangumi","value":0}"#)))
    }

    func testPrimaryLinksAreBidirectionalAndNamespaced() throws {
        let dataset = try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"202"},{"site":"aniList","id":"303"},{"site":"other","id":"nonnumeric"}"#)])
        let snapshot = try MappingSnapshot(datasets: [dataset])
        guard case .unique(let mapped, let evidence) = snapshot.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Expected direct primary match")
        }
        XCTAssertEqual(mapped, try id(.myAnimeList, 202))
        XCTAssertEqual(evidence.first?.provenance.revision, "primary-1")
        XCTAssertEqual(evidence.first?.provenance.attributions, [MappingDatasetMetadata.bangumiData])
        guard case .unique(let reverse, _) = snapshot.resolve(try id(.aniList, 303), to: .bangumi) else {
            return XCTFail("Expected direct reverse match")
        }
        XCTAssertEqual(reverse, try id(.bangumi, 101))
        XCTAssertEqual(snapshot.resolve(try id(.bangumi, 202), to: .myAnimeList), .unavailable)
        XCTAssertEqual(snapshot.resolve(try id(.bangumi, 101), to: .bangumi), .unavailable)
    }

    func testPrimaryMultipleIDsRemainAmbiguous() throws {
        let dataset = try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"202"},{"site":"mal","id":"203"}"#)])
        let snapshot = try MappingSnapshot(datasets: [dataset])
        guard case .ambiguous(let candidates, _) = snapshot.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Expected every asserted ID")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 202), id(.myAnimeList, 203)])
        let supplementary = try aggregate(#"{"101":202}"#)
        guard case .ambiguous(let retained, _) = snapshot.replacing(supplementary).resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Supplementary data must not disambiguate primary assertions")
        }
        XCTAssertEqual(retained, candidates)
    }

    func testExplicitNullDiffersFromMissingRecordAndMissingField() throws {
        let records = bytes(#"[{"bangumi_id":102,"source":"extlinker","conflict":false},{"bangumi_id":103,"mal_id":null,"source":"extlinker","conflict":false}]"#)
        let dataset = try MappingDataset.decodeAggregate(compact: bytes(#"{"101":null}"#), conflicts: bytes("[]"),
            revision: "aggregate-1", records: records)
        let snapshot = try MappingSnapshot(datasets: [dataset])
        for value in [101, 103] {
            guard case .knownUnmapped(let evidence) = snapshot.resolve(try id(.bangumi, value), to: .myAnimeList) else {
                return XCTFail("Explicit null is known unmapped")
            }
            XCTAssertEqual(evidence.first?.assertion, .knownUnmapped)
        }
        for value in [102, 104] {
            XCTAssertEqual(snapshot.resolve(try id(.bangumi, value), to: .myAnimeList), .unavailable)
        }
        XCTAssertEqual(snapshot.resolve(try id(.bangumi, 101), to: .aniList), .unavailable)
    }

    func testReverseManyToManyPreservesEveryCandidate() throws {
        let dataset = try MappingDataset.decodeAggregate(compact: bytes(#"{"101":202}"#), conflicts: bytes("[]"),
            revision: "aggregate-1", reverse: bytes(#"{"202":[101,102],"204":[103,104],"205":[]}"#))
        let snapshot = try MappingSnapshot(datasets: [dataset])
        for (mal, bgm) in [(202, [101, 102]), (204, [103, 104])] {
            guard case .ambiguous(let candidates, _) = snapshot.resolve(try id(.myAnimeList, mal), to: .bangumi) else {
                return XCTFail("Reverse arrays must remain one-to-many")
            }
            XCTAssertEqual(candidates, try bgm.map { try id(.bangumi, $0) })
        }
        guard case .unique(let reverseOnly, _) = snapshot.resolve(try id(.bangumi, 103), to: .myAnimeList) else {
            return XCTFail("Reverse data also asserts a direct link")
        }
        XCTAssertEqual(reverseOnly, try id(.myAnimeList, 204))
        guard case .knownUnmapped = snapshot.resolve(try id(.myAnimeList, 205), to: .bangumi) else {
            return XCTFail("Explicit empty reverse list is known unmapped")
        }
    }

    func testConflictRetainsChosenRejectedAndBothDirections() throws {
        let conflicts = #"[{"bangumi_id":101,"chosen":{"mal_id":202,"source":"BangumiExtLinker"},"rejected":{"mal_id":303,"source":"bangumi-data"}}]"#
        let snapshot = try MappingSnapshot(datasets: [aggregate(#"{"101":202}"#, conflicts: conflicts)])
        guard case .conflict(let candidates, let evidence) = snapshot.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Known disagreement must not become a chosen unique match")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 202), id(.myAnimeList, 303)])
        XCTAssertTrue(evidence.contains { $0.upstreamLabels == ["BangumiExtLinker", "bangumi-data"] })
        for value in [202, 303] {
            guard case .conflict(let reverse, _) = snapshot.resolve(try id(.myAnimeList, value), to: .bangumi) else {
                return XCTFail("Reverse lookup must retain the conflict marker")
            }
            XCTAssertEqual(reverse, try [id(.bangumi, 101)])
        }
    }

    func testCrossSourceAdditionsAreAmbiguousAndExplicitNullConflicts() throws {
        let primary = try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"303"}"#)])
        let additions = try MappingSnapshot(datasets: [primary, aggregate(#"{"101":202}"#)])
        guard case .ambiguous(let candidates, let positiveEvidence) = additions.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Neither source's positive assertion may override the other")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 202), id(.myAnimeList, 303)])
        XCTAssertEqual(Set(positiveEvidence.map(\.provenance.source)), [.bangumiData, .aggregate])
        let contradiction = try MappingSnapshot(datasets: [primary, aggregate(#"{"101":null}"#)])
        guard case .conflict(_, let conflictingEvidence) = contradiction.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("An explicit no-mapping assertion contradicts a positive link")
        }
        XCTAssertEqual(Set(conflictingEvidence.map(\.provenance.source)), [.bangumiData, .aggregate])
        let matching = try MappingSnapshot(datasets: [primary, aggregate(#"{"101":303}"#)])
        guard case .unique(_, let evidence) = matching.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Identical direct assertions support the same ID")
        }
        XCTAssertEqual(Set(evidence.map(\.provenance.source)), [.bangumiData, .aggregate])
    }

    func testReplacementRemovesOldRevisionAndKeepsOtherSource() throws {
        let old = try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"202"}"#)])
        let next = try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"303"}"#)], revision: "primary-2")
        let original = try MappingSnapshot(datasets: [old, aggregate(#"{"104":204}"#)])
        let updated = original.replacing(next)
        XCTAssertEqual(updated.resolve(try id(.myAnimeList, 202), to: .bangumi), .unavailable)
        guard case .unique(let replacement, let evidence) = updated.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Expected only replacement revision")
        }
        XCTAssertEqual(replacement, try id(.myAnimeList, 303))
        XCTAssertTrue(evidence.allSatisfy { $0.provenance.revision == "primary-2" })
        guard case .unique = updated.resolve(try id(.bangumi, 104), to: .myAnimeList) else {
            return XCTFail("Replacing primary must retain supplementary source")
        }
        guard case .unique(let retained, _) = original.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Original snapshot must remain immutable")
        }
        XCTAssertEqual(retained, try id(.myAnimeList, 202))
        XCTAssertThrowsError(try MappingSnapshot(datasets: [old, next]))
        XCTAssertEqual(updated.removing(.aggregate).resolve(try id(.bangumi, 104), to: .myAnimeList), .unavailable)
    }

    func testMalformedInputFailsBeforeAnyReplacement() throws {
        let original = try MappingSnapshot(datasets: [aggregate(#"{"101":202}"#)])
        for compact in [#"{"01":202}"#, #"{"101":0}"#, #"{"101":"202"}"#] {
            XCTAssertThrowsError(try aggregate(compact))
        }
        XCTAssertThrowsError(try aggregate(#"{"101":202}"#, conflicts: #"[{"bangumi_id":101}]"#))
        XCTAssertThrowsError(try primary(items: [item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"-1"}"#)]))
        XCTAssertThrowsError(try MappingDataset.decodeAggregate(compact: bytes("{}"), conflicts: bytes("[]"),
            revision: "bad", reverse: bytes(#"{"202":[101,0]}"#)))
        guard case .unique(let retained, _) = original.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("A failed load cannot mutate the retained snapshot")
        }
        XCTAssertEqual(retained, try id(.myAnimeList, 202))
    }

    func testNoTitleOrTransitiveIdentityInference() throws {
        let sameTitle = try primary(items: [
            item(sites: #"{"site":"bangumi","id":"101"}"#),
            item(sites: #"{"site":"mal","id":"202"}"#)
        ])
        let titles = try MappingSnapshot(datasets: [sameTitle])
        XCTAssertEqual(titles.resolve(try id(.bangumi, 101), to: .myAnimeList), .unavailable)
        let disconnected = try primary(items: [
            item(sites: #"{"site":"bangumi","id":"101"},{"site":"mal","id":"202"}"#),
            item(sites: #"{"site":"bangumi","id":"101"},{"site":"aniList","id":"303"}"#)
        ])
        let snapshot = try MappingSnapshot(datasets: [disconnected])
        XCTAssertEqual(snapshot.resolve(try id(.myAnimeList, 202), to: .aniList), .unavailable)
    }

    func testRecordsAndReverseCannotSilentlyOverrideCompact() throws {
        let records = bytes(#"[{"bangumi_id":101,"mal_id":303,"source":"extlinker","conflict":false}]"#)
        let dataset = try MappingDataset.decodeAggregate(compact: bytes(#"{"101":202}"#), conflicts: bytes("[]"),
            revision: "aggregate-1", records: records)
        guard case .ambiguous(let candidates, _) = try MappingSnapshot(datasets: [dataset]).resolve(id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Components must retain opposing assertions")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 202), id(.myAnimeList, 303)])
    }

    func testClientDefaultsAndRequestIsolation() async throws {
        let document = bytes(#"{"siteMeta":{},"items":[]}"#)
        let client = try MappingDatasetClient { request in
            XCTAssertEqual(request.url?.absoluteString, "https://unpkg.com/bangumi-data@0.3.239/dist/data.json")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return (document, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let loaded = try await client.loadPrimary()
        XCTAssertEqual(loaded.provenance.revision, "0.3.239")
        let pinned = try MappingAggregateEndpoints.githubCommit(String(repeating: "a", count: 40))
        XCTAssertTrue(pinned.compact.path.contains(String(repeating: "a", count: 40)))
        XCTAssertTrue(pinned.conflicts.path.hasSuffix("/conflicts.json"))
        XCTAssertThrowsError(try MappingAggregateEndpoints.githubCommit("main"))
        XCTAssertThrowsError(try MappingPrimaryEndpoint(url: URL(string: "http://example.invalid/data")!, revision: "1"))
        XCTAssertThrowsError(try MappingPrimaryEndpoint(url: URL(string: "https://user:secret@example.invalid/data")!, revision: "1"))
    }

    func testClientLoadsRequiredConflictsAtTheSameCommit() async throws {
        let conflicts = Data(#"[{"bangumi_id":101,"chosen":{"mal_id":202,"source":"BangumiExtLinker"},"rejected":{"mal_id":303,"source":"bangumi-data"}}]"#.utf8)
        let client = try MappingDatasetClient { request in
            let data = request.url!.lastPathComponent == "conflicts.json"
                ? conflicts : Data(#"{"101":202}"#.utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let dataset = try await client.loadAggregate(gitCommit: String(repeating: "a", count: 40))
        guard case .conflict(let candidates, _) = try MappingSnapshot(datasets: [dataset]).resolve(id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("Fetching a compact winner must also fetch its opposing conflict assertions")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 202), id(.myAnimeList, 303)])
    }

    func testRecordsRetainNullAlongsideAnAlternateCandidate() throws {
        let records = bytes(#"[{"bangumi_id":101,"mal_id":null,"alternate_mal_id":303,"source":"extlinker","conflict":false}]"#)
        let dataset = try MappingDataset.decodeAggregate(compact: bytes("{}"), conflicts: bytes("[]"),
            revision: "aggregate-1", records: records)
        let snapshot = try MappingSnapshot(datasets: [dataset])
        guard case .conflict(let candidates, let evidence) = snapshot.resolve(try id(.bangumi, 101), to: .myAnimeList) else {
            return XCTFail("An alternate candidate must not erase explicit null")
        }
        XCTAssertEqual(candidates, try [id(.myAnimeList, 303)])
        XCTAssertTrue(evidence.contains { $0.assertion == .knownUnmapped })
    }

    func testClientRequiresSuccessAndSizeLimit() async throws {
        let failed = try MappingDatasetClient { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await failed.loadPrimary()
            XCTFail("Non-success HTTP response must fail")
        } catch {
            XCTAssertEqual(error as? MappingDataError, .httpStatus(503))
        }
        let oversized = try MappingDatasetClient(maximumComponentBytes: 1) { request in
            (Data([1, 2]), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await oversized.loadPrimary()
            XCTFail("Oversized component must fail")
        } catch {
            XCTAssertEqual(error as? MappingDataError, .responseTooLarge)
        }
    }

    func testRevisionBoundLoaderRejectsMismatchAndMalformedConflicts() async throws {
        let client = try MappingDatasetClient()
        do {
            _ = try await client.loadAggregate(revision: "requested") { _ in
                try MappingAggregatePayload(revision: "other", compact: Data("{}".utf8), conflicts: Data("[]".utf8))
            }
            XCTFail("Mismatched revisions must fail")
        } catch {
            XCTAssertEqual(error as? MappingDataError, .inconsistentRevision)
        }
        do {
            _ = try await client.loadAggregate(revision: "requested") { revision in
                try MappingAggregatePayload(revision: revision, compact: Data(#"{"101":202}"#.utf8), conflicts: Data("{}".utf8))
            }
            XCTFail("A valid compact map cannot hide malformed required conflicts")
        } catch is DecodingError {
            // Expected: no partially decoded MappingDataset was returned.
        }
    }

    func testCancellationPropagates() async throws {
        let client = try MappingDatasetClient { _ in throw CancellationError() }
        do {
            _ = try await client.loadPrimary()
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {
            // No retry or fallback turns cancellation into a successful empty dataset.
        }
    }

    private func id(_ catalog: Catalog, _ value: Int) throws -> CatalogSubjectID {
        try CatalogSubjectID(catalog: catalog, value: value)
    }

    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    private func item(sites: String) -> String {
        #"{"title":"Same synthetic title","titleTranslate":{},"type":"tv","lang":"ja","begin":"2030-01-01","end":"","sites":["# + sites + "]}"
    }

    private func primary(items: [String], revision: String = "primary-1") throws -> MappingDataset {
        try MappingDataset.decodePrimary(bytes(#"{"siteMeta":{},"items":["# + items.joined(separator: ",") + "]}"), revision: revision)
    }

    private func aggregate(_ compact: String, conflicts: String = "[]") throws -> MappingDataset {
        try MappingDataset.decodeAggregate(compact: bytes(compact), conflicts: bytes(conflicts), revision: "aggregate-1")
    }
}
