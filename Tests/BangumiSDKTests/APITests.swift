import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import BangumiSDK

final class APITests: XCTestCase {
    func testSearchUsesBearerHeaderAndPreservesUnknownSubjectType() async throws {
        let stub = Stub(status: 200, body: #"{"data":[{"id":12,"type":87,"name":"Native","name_cn":"Localized","eps":9,"total_episodes":11,"images":{"medium":"https://img.example/medium.jpg","large":null}}],"total":1,"limit":20,"offset":0}"#)
        let client = try BangumiClient(
            userAgent: "BangumiSDKTests/1.0",
            accessToken: { "test-token" },
            transport: { request in try await stub.send(request) }
        )

        let page = try await client.searchSubjects(query: "A title", type: BangumiSubjectType(rawValue: 87))
        let requests = await stub.requests
        let request = try XCTUnwrap(requests.first)

        XCTAssertEqual(page.total, 1)
        XCTAssertEqual(page.data.first?.type.rawValue, 87)
        XCTAssertEqual(page.data.first?.nameCN, "Localized")
        XCTAssertEqual(page.data.first?.totalEpisodes, 11)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "BangumiSDKTests/1.0")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertFalse(try XCTUnwrap(request.url?.absoluteString).contains("test-token"))
        let json = try XCTUnwrap(request.httpBody).jsonObject()
        XCTAssertEqual(json["keyword"] as? String, "A title")
        let filter = try XCTUnwrap(json["filter"] as? [String: Any])
        XCTAssertEqual(filter["type"] as? [Int], [87])
    }

    func testCollection404IsAmbiguousUnavailableAndDoesNotExposeResponseBody() async throws {
        let secretText = "private server detail"
        let stub = Stub(status: 404, body: "{\"message\":\"\(secretText)\"}")
        let client = try makeClient(stub: stub)

        do {
            _ = try await client.collection(username: "person/name", subjectID: 34)
            XCTFail("Expected collection-unavailable error")
        } catch let error as BangumiAPIError {
            XCTAssertEqual(error, .collectionUnavailable)
            XCTAssertFalse(String(describing: error).contains(secretText))
        }

        let requests = await stub.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertTrue(try XCTUnwrap(request.url?.absoluteString).contains("person%2Fname"))
    }

    func testCollectionKeepsUnrecognizedStateAndSubjectType() async throws {
        let stub = Stub(status: 200, body: #"{"subject_id":34,"subject_type":91,"type":63,"ep_status":5}"#)
        let client = try makeClient(stub: stub)

        let collection = try await client.collection(username: "reader", subjectID: 34)

        XCTAssertEqual(collection.subjectType.rawValue, 91)
        XCTAssertEqual(collection.state.rawValue, 63)
        XCTAssertEqual(collection.episodeProgress, 5)
    }

    func testPageRejectsMissingRequiredData() async throws {
        let stub = Stub(status: 200, body: #"{"total":0,"limit":20,"offset":0}"#)
        let client = try makeClient(stub: stub)

        do {
            _ = try await client.searchSubjects(query: "A title", type: .book)
            XCTFail("Expected malformed-response error")
        } catch let error as BangumiAPIError {
            XCTAssertEqual(error, .malformedResponse)
        }
    }

    func testUserSubjectAndEpisodeReadEndpointsDecodeTheirWireFields() async throws {
        let userStub = Stub(
            status: 200,
            body: #"{"id":7,"username":"reader","nickname":"Reader"}"#
        )
        let user = try await makeClient(stub: userStub).currentUser()
        XCTAssertEqual(user, BangumiUser(id: 7, username: "reader", nickname: "Reader"))
        let userRequests = await userStub.requests
        let userRequest = try XCTUnwrap(userRequests.first)
        XCTAssertEqual(userRequest.url?.path, "/v0/me")

        let subjectStub = Stub(
            status: 200,
            body: #"{"id":45,"type":2,"name":"Native","name_cn":"Localized","eps":12,"total_episodes":13,"images":{}}"#
        )
        let subject = try await makeClient(stub: subjectStub).subject(id: 45)
        XCTAssertEqual(subject.id, 45)
        XCTAssertEqual(subject.episodes, 12)
        XCTAssertEqual(subject.totalEpisodes, 13)

        let episodesStub = Stub(
            status: 200,
            body: #"{"data":[{"episode":{"id":101,"type":0,"sort":13,"ep":1,"name":"Episode","name_cn":"Localized episode","airdate":"","comment":0,"duration":"24m","desc":"","disc":0},"type":73}],"total":1,"limit":100,"offset":0}"#
        )
        let page = try await makeClient(stub: episodesStub).collectionEpisodes(subjectID: 45)
        XCTAssertNil(page.data.first?.episode.subjectID)
        XCTAssertEqual(page.data.first?.episode.episodeNumber, 1)
        XCTAssertEqual(page.data.first?.episode.sort, 13)
        XCTAssertEqual(page.data.first?.type.rawValue, 73)
        let episodesRequests = await episodesStub.requests
        let episodesRequest = try XCTUnwrap(episodesRequests.first)
        XCTAssertEqual(episodesRequest.url?.path, "/v0/users/-/collections/45/episodes")
    }

    func testMutationsUseRestrictedPatchPayloadsAndRequire204() async throws {
        let stub = Stub(status: 204, body: "")
        let client = try makeClient(stub: stub, token: "write-token")

        try await client.updateBookProgress(subjectID: 45, progress: 8)
        try await client.markEpisodesWatched(subjectID: 45, episodeIDs: [101, 102])
        try await client.updateCollectionState(subjectID: 45, state: .done)

        let requests = await stub.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PATCH", "PATCH", "PATCH"])
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/v0/users/-/collections/45",
            "/v0/users/-/collections/45/episodes",
            "/v0/users/-/collections/45"
        ])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer write-token" })
        XCTAssertEqual(try XCTUnwrap(requests[0].httpBody).jsonObject() as? [String: Int], ["ep_status": 8])
        let episodes = try XCTUnwrap(requests[1].httpBody).jsonObject()
        XCTAssertEqual(episodes["episode_id"] as? [Int], [101, 102])
        XCTAssertEqual(episodes["type"] as? Int, 2)
        XCTAssertEqual(try XCTUnwrap(requests[2].httpBody).jsonObject() as? [String: Int], ["type": 2])
    }

    func testInvalidMutationAndPageInputsDoNotDispatch() async throws {
        let stub = Stub(status: 204, body: "")
        let client = try makeClient(stub: stub, token: "write-token")

        await assertInvalidInput {
            try await client.updateCollectionState(subjectID: 45, state: BangumiCollectionState(rawValue: 99))
        }
        await assertInvalidInput {
            try await client.markEpisodesWatched(subjectID: 45, episodeIDs: [])
        }
        await assertInvalidInput {
            try await client.markEpisodesWatched(subjectID: 45, episodeIDs: [101, 101])
        }
        await assertInvalidInput {
            _ = try await client.collectionEpisodes(subjectID: 45, limit: 1_001)
        }

        let requests = await stub.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testMutationTreatsNon204AsUnacknowledged() async throws {
        let stub = Stub(status: 200, body: "")
        let client = try makeClient(stub: stub, token: "write-token")

        do {
            try await client.updateCollectionState(subjectID: 45, state: .done)
            XCTFail("Expected rejected mutation acknowledgment")
        } catch let error as BangumiAPIError {
            XCTAssertEqual(error, .unexpectedStatus(200))
        }
    }

    func testMutationTransportFailureIsReportedAsUnknownOutcome() async throws {
        let stub = Stub(failure: StubFailure.failed)
        let client = try makeClient(stub: stub, token: "write-token")

        do {
            try await client.updateCollectionState(subjectID: 45, state: .done)
            XCTFail("Expected unknown mutation outcome")
        } catch let error as BangumiAPIError {
            XCTAssertEqual(error, .mutationOutcomeUnknown)
        }
    }

    func testNativeRedirectPolicyRefusesCredentialForwardingOutsideTheAPIOrigin() throws {
        let origin = try XCTUnwrap(URL(string: "https://api.bgm.tv/v0/me"))
        let response = try XCTUnwrap(HTTPURLResponse(url: origin, statusCode: 302, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let policy = BangumiRedirectPolicy()
        for destination in [
            "https://example.invalid/v0/me",
            "http://api.bgm.tv/v0/me",
            "https://api.bgm.tv:444/v0/me",
            "https://api.bgm.tv.example.invalid/v0/me",
            "https://user:password@api.bgm.tv/v0/me"
        ] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: destination)))
            request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
            var forwarded: URLRequest? = request
            policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                forwarded = $0
            }
            XCTAssertNil(forwarded, destination)
        }
        let trusted = URLRequest(url: origin)
        var forwarded: URLRequest?
        policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: trusted) {
            forwarded = $0
        }
        XCTAssertEqual(forwarded?.url, origin)
    }

    func testCancellationAfterDispatchCannotPublishAnAcknowledgedMutation() async throws {
        let client = try BangumiClient(userAgent: "SDKTests/1", accessToken: { "synthetic" }) { request in
            withUnsafeCurrentTask { $0?.cancel() }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
        }
        let operation = Task { try await client.updateBookProgress(subjectID: 101, progress: 2) }
        switch await operation.result {
        case .success: XCTFail("A cancelled mutation must not publish success.")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
    }

    private func assertInvalidInput(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Expected invalid-input error")
        } catch let error as BangumiAPIError {
            XCTAssertEqual(error, .invalidInput)
        } catch {
            XCTFail("Received unexpected error: \(error)")
        }
    }

    private func makeClient(stub: Stub, token: String? = nil) throws -> BangumiClient {
        try BangumiClient(
            userAgent: "BangumiSDKTests/1.0",
            accessToken: { token },
            transport: { request in try await stub.send(request) }
        )
    }
}

private enum StubFailure: Error {
    case failed
}

private actor Stub {
    private let status: Int
    private let body: Data
    private let failure: StubFailure?
    private(set) var requests: [URLRequest] = []

    init(status: Int = 200, body: String = "{}", failure: StubFailure? = nil) {
        self.status = status
        self.body = Data(body.utf8)
        self.failure = failure
    }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let failure { throw failure }
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url),
            statusCode: status,
            httpVersion: nil,
            headerFields: nil
        ))
        return (body, response)
    }
}

private extension Data {
    func jsonObject() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: self) as? [String: Any])
    }
}
