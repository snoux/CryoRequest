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

    /// 模拟底层进度，验证共享者各自收到通知，取消后只移除自己的回调。 Verify independent progress callbacks and cancellation on a shared request.
    @MainActor func testSharedProgressAndCancellation() async throws {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        defer { a.cancel(); b.cancel() }
        let request = try await a.underlyingRequest()
        let other = try await b.underlyingRequest()
        XCTAssertTrue(request === other)
        var first = [Double]()
        var second = [Double]()
        a.progress { _ in XCTFail("同一结果只使用最新的进度回调") }
        a.progress { first.append($0) }
        b.progress { second.append($0) }
        let progress = Progress(totalUnitCount: 4)
        progress.completedUnitCount = 1
        try XCTUnwrap(request.uploadProgressHandler).handler(progress)
        b.cancel()
        progress.completedUnitCount = 2
        try XCTUnwrap(request.uploadProgressHandler).handler(progress)
        XCTAssertEqual(first, [0.25, 0.5])
        XCTAssertEqual(second, [0.25])
    }

    func testCallbackCancellationIsLocalAndDeliveredOnce() async throws {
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
        let live = try await b.underlyingRequest()
        XCTAssertFalse(live.isCancelled)
        b.cancel()
    }

    func testConcurrentJoin() async throws {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let results = await withTaskGroup(of: CryoResult.self) { group in
            for _ in 0..<24 { group.addTask { net.request(endpoint) } }
            var joined = [CryoResult]()
            for await result in group { joined.append(result) }
            return joined
        }
        var requests = [DataRequest]()
        for result in results { requests.append(try await result.underlyingRequest()) }
        XCTAssertEqual(Set(requests.map(\.id)).count, 1)
        results.forEach { $0.cancel() }
        XCTAssertTrue(requests[0].isCancelled)
    }

    func testCancellingOldSubscriptionDoesNotAffectReplacement() async throws {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let old = net.request(endpoint)
        let previous = try await old.underlyingRequest()
        previous.cancel()

        let replacement = net.request(endpoint)
        defer { replacement.cancel() }
        let current = try await replacement.underlyingRequest()
        XCTAssertFalse(previous === current)
        old.cancel()
        XCTAssertFalse(current.isCancelled)
        let other = net.request(endpoint)
        defer { other.cancel() }
        let shared = try await other.underlyingRequest()
        XCTAssertTrue(shared === current)
    }

    func testDefaultAndOverride() async throws {
        for net in [client(), client(.share)] {
            let endpoint = CryoEndpoint(path: "/wait", duplicatePolicy: net.getConfiguration().duplicatePolicy == .allow ? nil : .allow)
            let a = net.request(endpoint)
            let b = net.request(endpoint)
            let one = try await a.underlyingRequest()
            let two = try await b.underlyingRequest()
            XCTAssertFalse(one === two)
            a.cancel()
            b.cancel()
        }
    }

    func testRejectWithoutSendingAndRetryAfterCancel() async throws {
        let net = client()
        let endpoint = CryoEndpoint(path: "/wait", duplicatePolicy: .reject)
        let first = net.request(endpoint, parameters: ["a": 1, "b": 2])
        let active = try await first.underlyingRequest()
        let blocked = net.request(endpoint, parameters: ["b": 2, "a": 1])
        defer { first.cancel(); blocked.cancel() }
        do {
            _ = try await blocked.json()
            XCTFail()
        } catch let error as CryoFailure { XCTAssertEqual(error.kind, .duplicate) }
        do { _ = try await blocked.underlyingRequest(); XCTFail() }
        catch let failure as CryoFailure { XCTAssertEqual(failure.kind, .duplicate) }
        first.cancel()
        let next = net.request(endpoint, parameters: ["a": 1, "b": 2])
        let retry = try await next.underlyingRequest()
        XCTAssertFalse(retry === active)
        next.cancel()
    }

    func testShareIndependentReadsAndNoCache() async throws {
        let net = client()
        let endpoint = CryoEndpoint(path: "/ok", method: .get, duplicatePolicy: .share)
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        let one = try await a.underlyingRequest()
        let two = try await b.underlyingRequest()
        XCTAssertTrue(one === two)
        let done = expectation(description: "callback")
        a.json { json in
            XCTAssertEqual(json["value"].int, 42)
            done.fulfill()
        }
        let value = try await b.model(Int.self, keyPath: "value")
        XCTAssertEqual(value, 42)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(one.tasks.count, 1)
        let next = net.request(endpoint)
        let later = try await next.underlyingRequest()
        XCTAssertFalse(later === one)
        next.cancel()
    }

    func testOneCancelledTaskKeepsOtherSubscriberAlive() async throws {
        let net = client(.share)
        let endpoint = CryoEndpoint(path: "/wait")
        let first = net.request(endpoint)
        let second = net.request(endpoint)
        let one = try await first.underlyingRequest()
        let two = try await second.underlyingRequest()
        XCTAssertTrue(one === two)
        let task = Task { try await first.rawData() }
        task.cancel()
        _ = await task.result
        XCTAssertFalse(two.isCancelled)
        second.cancel()
        XCTAssertTrue(one.isCancelled)
    }

    @MainActor func testAccountAndRequestIsolation() async throws {
        let session = CryoSession()
        try session.login(token: "one")
        let net = client(.share, session: session)
        let endpoint = CryoEndpoint(path: "/wait")
        let a = net.request(endpoint)
        let b = net.request(endpoint)
        let one = try await a.underlyingRequest()
        let two = try await b.underlyingRequest()
        XCTAssertTrue(one === two)
        let other = [
            net.request(endpoint, parameters: ["id": 2]),
            net.request(endpoint, headers: [.idempotencyKey("other")]),
            net.request(.init(path: "/wait", sendToken: false)),
            net.request(.init(path: "/wait", method: .get))
        ]
        for result in other { _ = try await result.underlyingRequest() }
        try session.login(token: "two")
        let changed = net.request(endpoint)
        for result in other + [changed] {
            let separate = try await result.underlyingRequest()
            XCTAssertFalse(separate === one)
            result.cancel()
        }
        a.cancel()
        b.cancel()
    }
}
