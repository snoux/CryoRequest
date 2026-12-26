import Alamofire
import Foundation
import XCTest
@testable import CryoRequest

final class DuplicateTests: XCTestCase {
    private func client(_ mode: CryoDuplicatePolicy = .allow, session: CryoSession? = nil) -> CryoRequest {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleStub.self]
        return CryoRequest {
            $0.session = Session(configuration: config)
            $0.baseURL = "https://example.invalid"
            $0.logging.level = .off
            $0.authSession = session
            $0.duplicatePolicy = mode
        }
    }

    func testCallbackCancellationIsLocalAndDeliveredOnce() async {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        let done = expectation(description: "local cancellation")
        a.json { _ in XCTFail() } failure: { failure in
            XCTAssertEqual(failure.kind, .cancelled)
            done.fulfill()
        }
        a.cancel()
        a.cancel()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertFalse(b.request.isCancelled)
        b.cancel()
    }

    func testConcurrentJoin() {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let lock = NSLock()
        var results = [CryoResult]()
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            let result = net.request(endpoint)
            lock.withLock { results.append(result) }
        }
        XCTAssertEqual(Set(results.map { $0.request.id }).count, 1)
        results.forEach { $0.cancel() }
        XCTAssertTrue(results[0].request.isCancelled)
    }

    func testDefaultAndOverride() {
        for net in [client(), client(.share)] {
            let endpoint = CryoEndpoint(path: "/wait", duplicatePolicy: net.getConfiguration().duplicatePolicy == .allow ? nil : .allow)
            let a = net.request(endpoint)
            let b = net.request(endpoint)
            XCTAssertFalse(a.request === b.request)
            a.cancel()
            b.cancel()
        }
    }

    func testRejectWithoutSendingAndRetryAfterCancel() async throws {
        let net = client()
        let endpoint = CryoEndpoint(path: "/wait", duplicatePolicy: .reject)
        let first = net.request(endpoint, parameters: ["a": 1, "b": 2])
        let blocked = net.request(endpoint, parameters: ["b": 2, "a": 1])
        defer { first.cancel(); blocked.cancel() }
        guard first.request !== blocked.request else { return XCTFail() }
        do {
            _ = try await blocked.json()
            XCTFail()
        } catch let error as CryoFailure { XCTAssertEqual(error.kind, .duplicate) }
        XCTAssertTrue(blocked.request.tasks.isEmpty)
        first.cancel()
        let next = net.request(endpoint, parameters: ["a": 1, "b": 2])
        XCTAssertFalse(next.request === first.request)
        next.cancel()
    }

    func testShareIndependentReadsAndNoCache() async throws {
        let net = client()
        let endpoint = CryoEndpoint(path: "/ok", method: .get, duplicatePolicy: .share)
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        XCTAssertTrue(a.request === b.request)
        let done = expectation(description: "callback")
        a.json { json in
            XCTAssertEqual(json["value"].int, 42)
            done.fulfill()
        }
        let value = try await b.model(Int.self, keyPath: "value")
        XCTAssertEqual(value, 42)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(a.request.tasks.count, 1)
        let next = net.request(endpoint)
        XCTAssertFalse(next.request === a.request)
        next.cancel()
    }

    func testOneCancelledTaskKeepsOtherSubscriberAlive() async {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let first = net.request(endpoint)
        let second = net.request(endpoint)
        XCTAssertTrue(first.request === second.request)
        let task = Task { try await first.rawData() }
        task.cancel()
        _ = await task.result
        XCTAssertFalse(second.request.isCancelled)
        second.cancel()
        XCTAssertTrue(first.request.isCancelled)
    }

    @MainActor func testAccountAndRequestIsolation() throws {
        let session = CryoSession()
        try session.login(token: "one")
        let net = client(.share, session: session)
        let endpoint = CryoEndpoint(path: "/wait")
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        XCTAssertTrue(a.request === b.request)
        let other = [
            net.request(endpoint, parameters: ["id": 2]),
            net.request(endpoint, headers: [.idempotencyKey("other")]),
            net.request(.init(path: "/wait", sendToken: false)),
            net.request(.init(path: "/wait", method: .get))
        ]
        try session.login(token: "two")
        let changed = net.request(endpoint)
        for result in other + [changed] {
            XCTAssertFalse(result.request === a.request)
            result.cancel()
        }
        a.cancel()
        b.cancel()
    }
}
