import Foundation
import Alamofire
import XCTest
import SwiftyJSON
@testable import CryoRequest

private actor TestTokens: CryoTokenManaging {
    var calls = 0
    var token: String? = "old"
    func getToken() async -> String? { token }
    func setToken(_ newToken: String) async { token = newToken }
    func clearToken() async { token = nil }
    func refreshToken() async -> String? {
        calls += 1
        try? await Task.sleep(nanoseconds: 100_000_000)
        token = "new"
        return token
    }
}

/// 使用独立的 Session，无需真实服务器，不注册全局 URLProtocol。 Use an isolated session without a server or global URLProtocol registration.
final class LifecycleStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        if url.path == "/wait" { return }
        let fresh = request.value(forHTTPHeaderField: "Authorization") == "Bearer new"
        var code = 200
        var headers = ["Content-Type": "application/json"]
        var body = "{\n\"value\":42\n}"
        switch url.path {
        case "/auth", "/always":
            if !fresh || url.path == "/always" { code = 401 }
        case "/auth-stream":
            if fresh {
                headers["Content-Type"] = "text/event-stream"
                body = "data: ok\n\n"
            } else { code = 401 }
        case "/denied": code = 403
        case "/conflict", "/blocked", "/business", "/expired":
            code = ["/conflict": 409, "/blocked": 403, "/expired": 401][url.path] ?? 200
            body = #"{"result":77,"hint":"  会话已结束  "}"#
        case "/malformed":
            code = 409
            body = "<html>private debug output</html>"
        case "/blank":
            code = 403
            body = #"{"result":78,"hint":"   "}"#
        case "/stream":
            headers["Content-Type"] = "text/event-stream; charset=utf-8"
            body = ": ping\r\ndata: 中文\r\ndata: 😀\r\n\r\ndata: incomplete"
        case "/lines":
            headers["Content-Type"] = "application/x-ndjson"
            body = "{\"value\":1}\r\n{\"value\":2}"
        case "/broken-lines":
            headers["Content-Type"] = "application/x-ndjson"
            body = "{\"value\":1}\nbroken\n{\"value\":3}"
        case "/limited":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Last-Event-ID"), "abc")
            headers["Retry-After"] = "7"
            code = 429
        default: break
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for byte in body.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NetworkLifecycleTests: XCTestCase {
    private let base = "https://example.invalid"
    private struct Payload: CryoJSONParseable, Codable, Sendable { let value: Int }

    private func network(_ tokens: TestTokens = TestTokens()) -> CryoRequest {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleStub.self]
        return CryoRequest {
            $0.baseURL = base
            $0.session = Session(configuration: config)
            $0.tokenManager = tokens
        }
    }

    func testParallel401AndBoundedRetry() async throws {
        let tokens = TestTokens()
        let net = network(tokens)
        let model = CryoEndpoint(path: "/auth", method: .get)
        let first = net.request(model)
        let second = net.request(model)
        async let a = first.model(Payload.self)
        async let b = second.model(Payload.self)
        let results = try await [a.value, b.value]
        XCTAssertEqual(results, [42, 42])
        let calls = await tokens.calls
        XCTAssertEqual(calls, 1)
        let denied = net.request(.init(path: "/always", method: .get))
        do {
            _ = try await denied.fullJSON()
            XCTFail("401 should fail")
        } catch let failure as CryoFailure {
            XCTAssertEqual(failure.kind, .authenticationExpired)
            let actualRequest = try await denied.underlyingRequest()
            XCTAssertEqual(actualRequest.retryCount, 1)
        }
    }

    func testChangedRevisionRejectsRefresh() async {
        let session = CryoDefaultAuthenticationSessionManager(isAuthenticated: true)
        let revision = await session.revision
        await session.markAuthenticated()
        let tokens = TestTokens()
        let success = await TokenRefreshCoordinator.shared.refresh(tokens, authorization: nil,
                                                                   session: session, revision: revision)
        XCTAssertFalse(success)
        let calls = await tokens.calls
        XCTAssertEqual(calls, 0)
    }

    func testAsyncCancellationDoesNotCancelAnotherSubscriber() async throws {
        let net = network()
        let shared = net.request(.init(path: "/wait", method: .get))
        shared.rawData { _ in XCTFail() }
        let reader = Task { try await shared.rawData() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        reader.cancel()
        if case .failure(let error) = await reader.result { XCTAssertTrue(error is CancellationError) }
        let live = try await shared.underlyingRequest()
        XCTAssertFalse(live.isCancelled)
        shared.cancel()

        let sole = net.request(.init(path: "/wait", method: .get))
        let underlying = try await sole.underlyingRequest()
        let only = Task { _ = try await sole.fullJSON() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        only.cancel()
        _ = await only.result
        XCTAssertTrue(underlying.isCancelled)
    }

    func testFragmentsForSingleSSEAndJSON() async throws {
        let net = network()
        var messages = [String]()
        for try await text in net.streamRequest(.init(path: "/stream", method: .get)).sseStream() {
            messages.append(text)
        }
        XCTAssertEqual(messages, ["中文\n😀"])
        for (path, expected) in [("/lines", [1, 2]), ("/document", [42])] {
            var values = [Int]()
            for try await item in net.streamRequest(.init(path: path, method: .get)).autoDecodableStream(Payload.self) {
                values.append(item.value)
            }
            XCTAssertEqual(values, expected)
        }
    }

    /// 一个订阅在第二行失败时，另一个订阅仍能读到全部分片。 A failure on the second line must not interrupt the other reader.
    func testStreamDecodeFailureIsLocalAndTerminal() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleStub.self]
        let session = Session(configuration: config, startRequestsImmediately: false)
        let request = session.streamRequest(base + "/broken-lines")
        let result = CryoStreamResult(request: request, session: session)
        let models = result.lineDelimitedDecodableStream(Payload.self)
        let raw = result.dataStream()
        request.resume()

        var values = [Int]()
        do {
            for try await model in models { values.append(model.value) }
            XCTFail("损坏的记录应结束模型订阅")
        } catch is DecodingError {}
        XCTAssertEqual(values, [1])
        var bytes = Data()
        for try await chunk in raw { bytes.append(chunk) }
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "{\"value\":1}\nbroken\n{\"value\":3}")
    }

    @MainActor func testJSONOwnershipAndMainActorCallbacks() async throws {
        let parameters: [String: any Sendable] = ["page": 1, "name": "示例"]
        let result = network().request(.init(path: "/document", method: .get), parameters: parameters)
        var raw = try await result.rawJSON()
        raw["value"] = 0
        let full = try await result.fullJSON()
        let selected = try await result.json(keyPath: "value")
        XCTAssertEqual(raw["value"].int, 0)
        XCTAssertEqual(full["value"].int, 42)
        XCTAssertEqual(selected.int, 42)

        let done = expectation(description: "每个订阅独立交付")
        done.expectedFulfillmentCount = 3
        var values: [Int] = []
        let receive: @MainActor @Sendable (JSON) -> Void = { json in
            MainActor.assertIsolated()
            values.append(json["value"].intValue)
            done.fulfill()
        }
        result.rawJSON(success: receive).fullJSON(success: receive).json(success: receive)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(values, [42, 42, 42])
    }

    @MainActor func testStreamControllerDeliversJSONOnMainActor() async {
        let result = network().streamRequest(.init(path: "/lines", method: .get))
        let controller = CryoStreamController(streamResult: result)
        let done = expectation(description: "逐行 JSON")
        var values: [Int] = []
        controller.startJSONStream { json in
            MainActor.assertIsolated()
            values.append(json["value"].intValue)
            if values.count == 2 { done.fulfill(); return false }
            return true
        }
        await fulfillment(of: [done], timeout: 2)
        controller.stop()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(values, [1, 2])
    }

    func testCancelledWaiterIgnoresLateAndRepeatedDelivery() async throws {
        let waiter = ResponseWaiter<Int>()
        let ready = expectation(description: "已登记等待者")
        let task = Task { try await waiter.wait { _ in ready.fulfill() } }
        await fulfillment(of: [ready], timeout: 2)
        task.cancel()
        do { _ = try await task.value; XCTFail("应当取消") } catch is CancellationError {}
        waiter.yield(1)
        waiter.finish(throwing: URLError(.timedOut))

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ResponseWaiter<Int>().wait { _ in XCTFail("已取消时不得注册") }
        }
        do { _ = try await cancelled.value; XCTFail("应当取消") } catch is CancellationError {}
    }

    @MainActor func testManagerSnapshotDeliveryAndPoolRemoval() async throws {
        let pool = CryoUploadManagerPool()
        let key = UUID().uuidString
        let url = try XCTUnwrap(URL(string: base + "/upload"))
        let manager = await pool.manager(for: key, uploadURL: url, modelType: Payload.self,
                                         interceptor: CryoDefaultInterceptor())
        let done = expectation(description: "任务快照")
        var received: UUID?
        await manager.onTasksUpdate { tasks in
            MainActor.assertIsolated()
            if let first = tasks.first { received = first.id; done.fulfill() }
        }
        let id = await manager.addTask(files: [.init(data: Data([1]), fileName: "a")])
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(received, id)

        struct Other: CryoJSONParseable, Sendable { init?(json: JSON) {} }
        await pool.removeManager(for: key, modelType: Other.self)
        let original = await pool.getManager(for: key, modelType: Payload.self)
        XCTAssertTrue(original === manager)
        await pool.removeManager(for: key, modelType: Payload.self)
        let replacement = await pool.manager(for: key, uploadURL: url, modelType: Payload.self,
                                              interceptor: CryoDefaultInterceptor())
        XCTAssertFalse(replacement === manager)
        let oldTasks = await manager.allTasks()
        XCTAssertTrue(oldTasks.isEmpty)
    }

    @MainActor func testDownloadDelegateReceivesTypedSnapshot() async {
        final class Observer: CryoDownloadManagerDelegate {
            let done = XCTestExpectation(description: "主执行器下载委托")
            var first: CryoDownloadTask?
            func downloadManagerDidUpdateActiveTasks(_ tasks: [CryoDownloadTask]) {
                MainActor.assertIsolated()
                first = tasks.first
                done.fulfill()
            }
        }
        let observer = Observer()
        let manager = CryoDownloadManager()
        await manager.addDelegate(observer)
        let id = await manager.addTask(pathOrURL: base + "/document", parameters: ["page": 2])
        await fulfillment(of: [observer.done], timeout: 2)
        XCTAssertEqual(observer.first?.id, id)
        XCTAssertEqual(observer.first?.parameters?["page"] as? Int, 2)
        await manager.removeDelegate(observer)
    }

    func testLimitsAndRedaction() {
        var parser = SSEParser(configuration: .init(maximumLineBytes: 8))
        XCTAssertEqual(parser.consume(Data("data:1234".utf8)), [.overflow])
        parser = SSEParser(configuration: .init(maximumEventBytes: 10))
        XCTAssertEqual(parser.consume(Data("data:a\ndata:b\n\n".utf8)), [.overflow])
        var log = CryoLogConfiguration()
        log.sensitiveKeys = ["pin"]
        let body = Data(#"{"items":[{"access_token":"hidden","PIN":"hidden","password":"hidden"}],"value":42}"#.utf8)
        XCTAssertFalse(log.preview(body).contains("hidden"))
        XCTAssertTrue(log.preview(body).contains("42"))
        XCTAssertFalse(log.preview(Data("hidden".utf8)).contains("hidden"))
    }

    @MainActor func testCursorAndRetryAfter() async {
        let stream = network().sseClient(path: "/limited", configuration: .init(maximumDelay: 1), lastEventID: "abc")
        let ready = expectation(description: "429")
        stream.connect { update in
            guard case .reconnecting(let seconds, let failure) = update else { return XCTFail() }
            XCTAssertEqual(seconds, 7)
            XCTAssertEqual(failure?.statusCode, 429)
            XCTAssertEqual(stream.state, .reconnecting)
            stream.cancel()
            ready.fulfill()
        }
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(stream.state, .idle)
    }

    @MainActor func testRetryBudgetAndOverflowTerminate() async {
        for (path, kind) in [("/limited", CryoFailure.Kind.http), ("/stream", .decoding)] {
            let policy = CryoSSEConfiguration(maximumRetries: 0, maximumLineBytes: 8)
            let stream = network().sseClient(path: path, configuration: policy, lastEventID: "abc")
            let done = expectation(description: path)
            stream.connect { update in
                if case .connected = update { return }
                guard case .failed(let error) = update else { return XCTFail() }
                XCTAssertEqual(error.kind, kind)
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 2)
            XCTAssertEqual(stream.state, .failed)
        }
    }

    func testDownloadResumeReusesRequestAndRestartUsesNewOne() async throws {
        let manager = CryoDownloadManager(maxConcurrentDownloads: 1, session: network().getConfiguration().session)
        let first = await manager.startDownload(pathOrURL: base + "/wait")
        let original = await manager.getTaskInfo(id: first)?.response
        XCTAssertNotNil(original)
        await manager.pauseTask(id: first)
        let second = await manager.startDownload(pathOrURL: base + "/wait")
        await manager.resumeTask(id: first)
        await manager.cancelTask(id: second)
        try await Task.sleep(nanoseconds: 60_000_000)
        let resumed = await manager.getTaskInfo(id: first)
        XCTAssertEqual(resumed?.state, .downloading)
        XCTAssertTrue(resumed?.response === original)
        await manager.pauseTask(id: first)
        await manager.cancelTask(id: first)
        XCTAssertTrue(original?.isCancelled == true)
        let cancelled = await manager.getTaskInfo(id: first)
        XCTAssertEqual(cancelled?.state, .cancelled)
        XCTAssertNil(cancelled?.control)
        await manager.resumeTask(id: first)
        try await Task.sleep(nanoseconds: 60_000_000)
        let restarted = await manager.getTaskInfo(id: first)
        XCTAssertEqual(restarted?.state, .downloading)
        XCTAssertFalse(restarted?.response === original)
        await manager.removeAllTasks(shouldDeleteFile: false)
    }

    /// 连续无效上传应逐项失败，最后的有效任务仍能拿到并发名额。 Invalid uploads must fail individually and leave a slot for the next valid task.
    @MainActor func testUploadQueueSkipsInvalidFilesAndReportsStart() async throws {
        let api = CryoRequest {
            $0.baseURL = base
            $0.session = network().getConfiguration().session
        }
        let manager = try api.uploadManager(.init(path: "/wait"), identifier: "invalid",
                                            model: Payload.self, maxConcurrentUploads: 1)
        let file = CryoUploadFile(data: Data([1]), fileName: "test.txt")
        let first = await manager.addTask(files: [file])
        await manager.startTask(id: first)
        for _ in 0..<256 {
            let id = await manager.addTask(files: [])
            await manager.startTask(id: id)
        }
        let last = await manager.addTask(files: [file])
        let started = expectation(description: "末尾任务启动")
        var reported = false
        await manager.uploadDidUpdate { task in
            if task.id == last, task.state == .uploading, !reported {
                reported = true
                started.fulfill()
            }
        }
        await manager.startTask(id: last)
        await manager.cancelTask(id: first)
        await fulfillment(of: [started], timeout: 3)
        let failures = await manager.failedTasks()
        XCTAssertEqual(failures.count, 256)
        await manager.cancelTask(id: last)
    }

    func testUploadDeleteReleasesSlot() async throws {
        let manager = CryoUploadManager<Payload>(uploadURL: URL(string: base + "/wait")!, maxConcurrentUploads: 1,
                                             interceptor: CryoDefaultInterceptor(), session: network().getConfiguration().session)
        let file = CryoUploadFile(data: Data([1]), fileName: "test.txt")
        let a = await manager.addTask(files: [file])
        let b = await manager.addTask(files: [file])
        await manager.startTask(id: a)
        await manager.startTask(id: b)
        await manager.deleteTask(id: a)
        try await Task.sleep(nanoseconds: 60_000_000)
        let task = await manager.getTask(id: b)
        XCTAssertEqual(task?.state, .uploading)
        await manager.cancelTask(id: b)
        let cancelled = await manager.getTask(id: b)
        XCTAssertEqual(cancelled?.state, .cancelled)
        XCTAssertNil(cancelled?.control)
        XCTAssertNil(cancelled?.cryoResult)
        await manager.resumeTask(id: b)
        let restarted = await manager.getTask(id: b)
        XCTAssertEqual(restarted?.state, .uploading)
        XCTAssertNotNil(restarted?.response)
        XCTAssertFalse(restarted?.response === task?.response)
        await manager.deleteAllTasks()
    }

    @MainActor func testSharedRefreshAcrossUploadDownloadAndSSE() async throws {
        let tokens = TestTokens()
        let net = network(tokens)
        let session = net.getConfiguration().session
        let interceptor = CryoDefaultInterceptor()
        let download = CryoDownloadManager(interceptor: interceptor, tokenManager: tokens, session: session)
        let upload = CryoUploadManager<Payload>(uploadURL: URL(string: base + "/auth")!, interceptor: interceptor,
                                            tokenManager: tokens, session: session)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("previous".utf8).write(to: file)
        let downloaded = expectation(description: "下载完成")
        let uploaded = expectation(description: "上传完成")
        let delivered = expectation(description: "订阅收到消息")
        let closed = expectation(description: "订阅正常结束")
        await download.onDownloadDidUpdate { task in
            if task.state == .failed { XCTFail("下载失败") }
            if task.state == .completed { downloaded.fulfill() }
        }
        await upload.uploadDidUpdate { task in
            if task.state == .failed { XCTFail("上传失败") }
            if task.state == .completed {
                XCTAssertEqual(task.model?.value, 42)
                uploaded.fulfill()
            }
        }
        let stream = net.sseClient(path: "/auth-stream", autoReconnect: false)
        stream.connect { update in
            if case .closed = update { closed.fulfill() }
            if case .event(let event) = update {
                XCTAssertEqual(event.data, "ok")
                delivered.fulfill()
            }
        }
        let id = await upload.addTask(files: [.init(data: Data([1]), fileName: "test.txt")])
        await upload.startTask(id: id)
        _ = await download.startDownload(pathOrURL: base + "/auth", destination: file)
        await fulfillment(of: [delivered, downloaded, uploaded, closed], timeout: 4)
        XCTAssertEqual(stream.state, .closed)
        let calls = await tokens.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try JSONDecoder().decode(Payload.self, from: Data(contentsOf: file)).value, 42)
    }

    /// 不等待网络传输进度，手动切换状态也应按顺序通知单任务订阅者。 Verify ordered state updates even without progress events.
    @MainActor func testDownloadStateUpdatesWithoutProgress() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LifecycleStub.self]
        let manager = CryoDownloadManager(baseURL: URL(string: base), maxConcurrentDownloads: 1,
                                          session: Session(configuration: config))
        var states = [CryoDownloadState]()
        let done = expectation(description: "取消通知")
        await manager.onDownloadDidUpdate { task in
            states.append(task.state)
            if task.state == .cancelled { done.fulfill() }
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = await manager.addTask(pathOrURL: "/wait", destination: target)
        await manager.startTask(id: id)
        await manager.pauseTask(id: id)
        await manager.resumeTask(id: id)
        await manager.cancelTask(id: id)
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(states, [.downloading, .paused, .downloading, .cancelled])
    }

    /// 一个已完成、一个已暂停的下载，整体进度应为一半，且剩余任务均已暂停。 One completed and one paused download should report half progress and a paused batch.
    @MainActor func testPausedDownloadBatchKeepsCompletedProgress() async {
        let manager = CryoDownloadManager(session: network().getConfiguration().session)
        let completed = expectation(description: "首项已完成")
        let paused = expectation(description: "剩余任务已暂停")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        await manager.onDownloadDidUpdate { task in
            if task.state == .completed { completed.fulfill() }
        }
        _ = await manager.startDownload(pathOrURL: base + "/ok", destination: file)
        await fulfillment(of: [completed], timeout: 3)
        let waiting = await manager.startDownload(pathOrURL: base + "/wait",
                                                  destination: file.appendingPathExtension("waiting"))
        var received = false
        await manager.onProgressUpdate { value, state in
            if state == .paused && !received {
                received = true
                XCTAssertEqual(value, 0.5)
                paused.fulfill()
            }
        }
        await manager.pauseTask(id: waiting)
        await fulfillment(of: [paused], timeout: 2)
        await manager.cancelTask(id: waiting)
    }

    /// 删除队首、队尾和中间任务后，重复启动保留原顺序，重新加入排到末尾。 Remove head, tail and middle entries. Duplicates keep their place and reinsertions go last.
    func testPendingTransferOrder() {
        var queue = PendingTransfers()
        let ids = (0..<6).map { _ in UUID() }
        for id in ids { queue.append(id) }
        queue.remove(ids[0])
        queue.remove(ids[5])
        queue.remove(ids[3])
        queue.remove(ids[3])
        queue.append(ids[2])
        queue.append(ids[3])
        for i in [1, 2, 4, 3] {
            XCTAssertEqual(queue.popFirst(), ids[i])
            XCTAssertFalse(queue.contains(ids[i]))
        }
        XCTAssertNil(queue.popFirst())
        queue.append(ids[0])
        XCTAssertEqual(queue.popFirst(), ids[0])
        XCTAssertNil(queue.popFirst())
    }

    func testMissingDownloadBaseURLReportsFailureBeforeSending() async throws {
        let manager = CryoDownloadManager()
        let id = await manager.startDownload(pathOrURL: "/relative")
        let task = await manager.getTaskInfo(id: id)
        XCTAssertEqual(task?.state, .failed)
        XCTAssertNotNil(task?.failure)
        XCTAssertNil(task?.response)
    }

    func testHTTPFailureNeverReplacesDownload() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data("keep".utf8)
        try original.write(to: file)
        let failed = expectation(description: "403")
        let interceptor = CryoDefaultInterceptor(handleFailure: { error, _ in
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertNotNil(error.responseData)
            failed.fulfill()
        })
        let manager = CryoDownloadManager(interceptor: interceptor, session: network().getConfiguration().session)
        let id = await manager.startDownload(pathOrURL: base + "/denied", destination: file)
        await fulfillment(of: [failed], timeout: 3)
        let snapshot = await manager.getTaskInfo(id: id)
        XCTAssertEqual(snapshot?.state, .failed)
        XCTAssertEqual(snapshot?.failure?.statusCode, 403)
        XCTAssertNil(snapshot?.control)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testStreamCancellationOnlyStopsLastConsumer() async throws {
        let net = network()
        let stream = net.streamRequest(.init(path: "/wait", method: .get))
        func reader() -> Task<Void, Error> {
            let subscription = stream.dataStream()
            return Task {
                for try await _ in subscription { XCTFail() }
            }
        }
        let first = reader()
        let second = reader()
        first.cancel()
        _ = await first.result
        XCTAssertFalse(stream.request.isCancelled)
        second.cancel()
        _ = await second.result
        XCTAssertTrue(stream.request.isCancelled)
    }

    func testEmptyRefreshIsRejected() async {
        let empty = EmptyRefresh()
        let refreshed = await TokenRefreshCoordinator.shared.refresh(empty, authorization: nil, session: nil, revision: nil)
        XCTAssertFalse(refreshed)
    }

    private final class EmptyRefresh: CryoDefaultTokenManager, @unchecked Sendable {
        override func refreshToken() async -> String? { "" }
    }

    #if DEBUG
    func testLoggerMasksHeadersQueryAndPayload() async throws {
        let config = network().getConfiguration()
        let logged = expectation(description: "logged")
        let net = CryoRequest {
            $0 = config
            $0.logging.level = .debug
            $0.logging.sensitiveKeys = ["pin"]
            $0.logging.output = { line in
                XCTAssertTrue(line.contains("HTTP 200"))
                XCTAssertTrue(line.contains("ms"))
                XCTAssertFalse(line.contains("Bearer old"))
                XCTAssertFalse(line.contains("hidden"))
                logged.fulfill()
            }
        }
        _ = try await net.request(.init(path: "/document?param=hidden"),
                                  parameters: ["pin": "hidden", "password": "hidden"]).rawData()
        await fulfillment(of: [logged], timeout: 2)
    }
    #endif
}
