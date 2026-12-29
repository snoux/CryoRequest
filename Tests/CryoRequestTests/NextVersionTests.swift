#if os(macOS)
import Alamofire
import Foundation
import SwiftyJSON
import XCTest
import os
@testable import CryoRequest

/// 记录并发回调，便于核对调用次数和日志内容。 Record concurrent callbacks to verify counts and log contents.
private final class Events: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: [String]())
    var lines: [String] { values.withLock { $0 } }
    func add(_ line: String) { values.withLock { $0.append(line) } }
}

/// 每个测试独立启动一个本机 HTTP 服务，确认 URLSession 实际发出的内容。 Start an isolated local HTTP server per test to inspect URLSession traffic.
final class NextVersionTests: XCTestCase {
    private var server = Process()
    private var base = ""
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let logs = Events()

    override func setUpWithError() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/http_server.py")
        let pipe = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [script.path]
        server.standardOutput = pipe
        try server.run()
        let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        base = "http://127.0.0.1:\(try XCTUnwrap(Int(port)))"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if server.isRunning { server.terminate(); server.waitUntilExit() }
        try? FileManager.default.removeItem(at: folder)
    }

    private func client(_ configure: (inout CryoRequestConfiguration) -> Void = { _ in }) -> CryoRequest {
        CryoRequest {
            $0.baseURL = base
            $0.session = Session(configuration: .ephemeral)
            $0.responseConfig = .standard(successCodes: [200])
            $0.defaultHeaders = [.init(name: "X-App", value: "ios"), .contentType(.json)]
            $0.logging.output = { [logs] in logs.add($0) }
            configure(&$0)
        }
    }

    private func stats(isolation: isolated (any Actor)? = #isolation) async throws -> sending JSON {
        try await client { $0.logging.level = .off }.request(.init(path: "/stats", method: .get)).json()
    }

    /// HTTP 服务回显原始查询和请求体，便于检查转义及编码顺序。 Echo the raw query and body to check escaping and encoding order.
    func testQueryWithBody() async throws {
        let api = client { $0.defaultHeaders = []; $0.duplicatePolicy = .share }
        let endpoint = CryoEndpoint(path: "/inspect?k=%2B&k=b")
        let query: CryoParameters = ["k": "中 +&", "list": [1, 2]]
        let json = try await api.request(endpoint, query: query, parameters: ["a": 1]).json()
        XCTAssertEqual(json["query"].string, "k=%2B&k=b&k=%E4%B8%AD%20%2B%26&list%5B%5D=1&list%5B%5D=2")
        XCTAssertEqual(json["body"].string, #"{"a":1}"#)
        XCTAssertTrue(json["content"].stringValue.hasPrefix("application/json"))
        let form = try await api.request(.init(path: "/inspect", encoding: .form),
                                         query: ["k": "v"], parameters: ["a": "+"]).json()
        XCTAssertEqual(form["body"].string, "a=%2B")
        XCTAssertTrue(form["content"].stringValue.hasPrefix("application/x-www-form-urlencoded"))
        XCTAssertEqual(form["query"].string, "k=v")
        let get = CryoEndpoint(path: "/inspect?k=1", method: .get)
        let a = api.request(get, query: ["k": 2], parameters: ["k": 3])
        let b = api.request(get, query: [:], parameters: ["k": 3])
        let first = try await a.json()
        let second = try await b.json()
        XCTAssertEqual(first["query"].string, "k=1&k=2&k=3")
        XCTAssertEqual(second["query"].string, "k=1&k=3")
    }

    /// 签名读取最终查询，敏感值不会随请求日志输出。 Sign the final query and redact sensitive fields in logs.
    func testQueryBeforeSigningAndLogMasking() async throws {
        struct Signer: CryoRequestAdapter {
            func adapt(_ request: URLRequest) async throws -> URLRequest {
                guard request.url?.query == "channel=ios&token=private-query-value" else {
                    throw URLError(.badURL)
                }
                return request
            }
        }
        struct Body: Codable, Sendable { let quantity: Int }
        let api = client { $0.requestAdapter = Signer() }
        let result = api.request(.init(path: "/echo"), query: ["channel": "ios", "token": "private-query-value"],
                                 parameters: Body(quantity: 2))
        let value = try await result.model(Body.self)
        XCTAssertEqual(value.quantity, 2)
        #if DEBUG
        XCTAssertTrue(logs.lines.joined().contains("channel"))
        XCTAssertFalse(logs.lines.joined().contains("private-query-value"))
        #endif
    }

    /// 未开启时忽略接口模拟；Release 显式开启时拒绝发送。 Ignore disabled stubs and reject explicitly enabled stubs in Release.
    func testStubSwitch() async throws {
        let route = CryoEndpoint(path: "/real", stub: .json("{}"))
        try await client().request(route).success()
        let offline = client { $0.stubEnabled = true }
        do { try await offline.request(.init(path: "/miss")).success(); XCTFail() } catch {}
        #if !DEBUG
        do { try await offline.request(route).success(); XCTFail() } catch {}
        #endif
        let counts = try await stats()
        XCTAssertEqual(counts["/real"].intValue, 1)
        XCTAssertEqual(counts["/miss"].intValue, 0)
    }

    /// 直接通过 JSON 读取标量，保留有效空串、零、false 和字面键。 Read scalars directly and preserve empty strings, zero, false and literal keys.
    func testDirectFieldConversions() {
        let json = JSON(parseJSON: #"{"id":7,"age":"18","flag":0,"name":"","a.b":"3.5","price":"12x","missing":null}"#)
        XCTAssertEqual(json.string("id"), "7")
        XCTAssertEqual(json.string("name", default: "匿名"), "")
        XCTAssertEqual(json.int("age"), 18)
        XCTAssertEqual(json.int64IfPresent("age"), 18)
        XCTAssertEqual(json.float("a.b"), 3.5)
        XCTAssertEqual(json.doubleIfPresent("a.b"), 3.5)
        XCTAssertFalse(json.bool("flag", default: true))
        XCTAssertEqual(json.int("flag", default: -1), 0)
        XCTAssertNil(json.decimalIfPresent("price"))
        XCTAssertNil(json.stringIfPresent("missing"))
        XCTAssertEqual(json.int("absent", default: -1), -1)
        XCTAssertEqual(json["age"].string, "18")
        // 单值转换和 JSON 取值共用规则，不需要创建中间对象。 Scalar conversion and JSON lookup share the same rules.
        XCTAssertEqual(10086.string, "10086")
        XCTAssertEqual("18".int, json.intIfPresent("age"))
        XCTAssertEqual("128.88".decimal?.description, "128.88")
        XCTAssertEqual("1".bool, true)
        XCTAssertEqual("3.14".double, 3.14)
        let mixed = JSON(parseJSON: #"{"active":true,"items":[],"meta":{},"id":9007199254740993}"#)
        XCTAssertEqual(mixed.string("active"), "true")
        XCTAssertEqual(mixed.boolIfPresent("active"), true)
        XCTAssertEqual(mixed.string("id"), "9007199254740993")
        XCTAssertNil(mixed.stringIfPresent("items"))
        XCTAssertNil(mixed.stringIfPresent("meta"))
    }

    #if DEBUG
    /// 两种模型使用同一份业务对象，缺失值、合法零和金额保持一致。 Both model paths must agree on missing values, valid zeros and amounts.
    private struct Fields: CryoJSONParseable, Equatable {
        let id: String
        let age: Int
        let balance: Decimal
        let vip: Bool
        let date: Date?
        init?(json: JSON) {
            guard let amount = json.decimalIfPresent("balance") else { return nil }
            id = json.string("user_id")
            age = json.int("age", default: -1)
            balance = amount
            vip = json.bool("vip", default: true)
            date = json.date("created", format: .seconds)
        }
    }

    /// 检查模拟传输的业务判断、解码、错误和取消。 Check business rules, decoding, errors and cancellation with stubs.
    func testStubPipeline() async throws {
        let api = client { $0.stubEnabled = true; $0.duplicatePolicy = .share }
        let raw = #"{"code":200,"data":{"user_id":10086,"age":"0","balance":"128.88","vip":0,"created":1}}"#
        let result = api.request(.init(path: "/mock", stub: .json(raw)))
        let empty = api.request(.init(path: "/mock", stub: .json(#"{"code":200,"data":[]}"#)))
        let fields = try await result.model(Fields.self)
        let native = try await result.model(NativeFields.self)
        XCTAssertEqual(fields.id, "10086")
        XCTAssertEqual(fields.age, 0)
        XCTAssertFalse(fields.vip)
        XCTAssertEqual(fields.balance.description, "128.88")
        XCTAssertEqual(fields.date, Date(timeIntervalSince1970: 1))
        XCTAssertEqual(native.id, fields.id)
        XCTAssertEqual(native.age, fields.age)
        XCTAssertEqual(native.balance, fields.balance)
        XCTAssertEqual(native.vip, fields.vip)
        XCTAssertEqual(native.date, fields.date)
        let rows = try await empty.model([Int].self)
        XCTAssertTrue(rows.isEmpty)
        do { _ = try await result.model(String.self, keyPath: "absent"); XCTFail() } catch {}
        do { try await api.request(.init(path: "/mock", stub: .json("{}", status: 500))).success(); XCTFail() }
        catch let error as CryoFailure { XCTAssertEqual(error.statusCode, 500) }
        do { try await api.request(.init(path: "/mock", stub: .json(#"{"code":77,"message":"失败"}"#))).success(); XCTFail() }
        catch let error as CryoFailure { XCTAssertEqual(error.businessCode, 77) }
        do { try await api.request(.init(path: "/mock", stub: .error(.timedOut))).success(); XCTFail() } catch {}
        let delayed = api.request(.init(path: "/mock", stub: .json(raw, delay: .seconds(5))))
        try await Task.sleep(for: .milliseconds(30))
        delayed.cancel()
        do { try await delayed.success(); XCTFail() }
        catch let error as CryoFailure { XCTAssertEqual(error.kind, .cancelled) }
        let mixed = client { $0.stubEnabled = true; $0.allowUnstubbedRequests = true; $0.duplicatePolicy = .share }
        let live = mixed.request(.init(path: "/slow-mixed"))
        let simulated = mixed.request(.init(path: "/slow-mixed", stub: .json(raw)))
        let preview = try await simulated.model(Fields.self)
        XCTAssertEqual(preview, fields)
        try await live.success()
        let counts = try await stats()
        XCTAssertEqual(counts["/slow-mixed"].intValue, 1)
        XCTAssertEqual(counts["/mock"].intValue, 0)
    }

    /// 原生容器主动调用转换方法，保留普通 Decodable 的严格解码。 Opt into field conversion without weakening default Decodable checks.
    private struct NativeFields: Decodable {
        enum CodingKeys: String, CodingKey { case user_id, age, balance, vip, created }
        let id: String
        let age: Int
        let balance: Decimal
        let vip: Bool
        let date: Date?
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = fields.string(.user_id)
            age = fields.int(.age, default: -1)
            balance = fields.decimal(.balance)
            vip = fields.bool(.vip, default: true)
            date = fields.date(.created, format: .seconds)
        }
    }
    #endif

    private struct Adapter: CryoRequestAdapter {
        var tenant = "1001"
        var events: Events? = nil
        var slow = false
        func adapt(_ request: URLRequest) async throws -> URLRequest {
            events?.add(tenant)
            if slow { try await Task.sleep(nanoseconds: 500_000_000) }
            var output = request
            output.setValue(tenant, forHTTPHeaderField: "Tenant")
            output.setValue("signature-only-secret", forHTTPHeaderField: "X-Sign")
            return output
        }
    }

    func testMixedParametersInlineAndAsVariable() async throws {
        let api = client()
        let endpoint = CryoEndpoint(path: "/echo", method: .get)
        let params: CryoParameters = ["name": "小明", "age": 18]
        for result in [api.request(endpoint, parameters: params),
                       api.request(endpoint, parameters: ["name": "小明", "age": 18])] {
            let query = try await result.model(String.self, keyPath: "query")
            var components = URLComponents()
            components.percentEncodedQuery = query
            let fields = try XCTUnwrap(components.queryItems)
            XCTAssertEqual(fields.count, 2)
            XCTAssertTrue(fields.contains(URLQueryItem(name: "name", value: "小明")))
            XCTAssertTrue(fields.contains(URLQueryItem(name: "age", value: "18")))
        }
        // GET 会将数字转成字符串，JSON 请求体则必须保留整数类型。 GET stringifies numbers while JSON bodies preserve integer types.
        struct Submitted: Decodable, Sendable {
            let name: String
            let age: Int
        }
        let submitted = try await api.request(.init(path: "/echo"), parameters: params).model(Submitted.self)
        XCTAssertEqual(submitted.name, "小明")
        XCTAssertEqual(submitted.age, 18)
    }

    func testPreparedRequestsAndNoHistoricalScore() async throws {
        let events = Events()
        let api = client { $0.duplicatePolicy = .share; $0.requestAdapter = Adapter(events: events) }
        let score = CryoEndpoint(path: "/score", method: .get)
        let a = api.request(score)
        let b = api.request(.init(path: "/score", method: .get, requestAdapter: Adapter(events: events)))
        let one = try await a.model(Int.self, keyPath: "number")
        let two = try await b.model(Int.self, keyPath: "number")
        XCTAssertEqual([one, two], [1, 1])
        XCTAssertEqual(events.lines.count, 2)
        let later = try await api.request(score).model(Int.self, keyPath: "number")
        XCTAssertEqual(later, 2)
        let other = api.request(.init(path: "/score", method: .get, requestAdapter: Adapter(tenant: "1002")))
        let same = api.request(score)
        let tenants = try await [other.json()["tenant"].stringValue, same.json()["tenant"].stringValue]
        XCTAssertEqual(tenants, ["1002", "1001"])
        for mode in [CryoDuplicatePolicy.allow, .reject] {
            let endpoint = CryoEndpoint(path: "/score", method: .get, duplicatePolicy: mode)
            let leader = api.request(endpoint)
            _ = try await leader.underlyingRequest()
            do { try await api.request(endpoint).success(); XCTAssertEqual(mode, .allow) }
            catch let failure as CryoFailure { XCTAssertEqual(failure.kind, .duplicate); XCTAssertEqual(mode, .reject) }
            try await leader.success()
        }
        let counts = try await stats()
        XCTAssertEqual(counts["/score"].int, 7)
        XCTAssertFalse(logs.lines.joined().contains("signature-only-secret"))
    }

    func testPrepareCancellationFailureAndAutomaticStart() async throws {
        struct Reject: CryoRequestAdapter {
            func adapt(_ request: URLRequest) throws -> URLRequest { throw URLError(.badURL) }
        }
        let api = client()
        let cancelled = api.request(.init(path: "/cancel", requestAdapter: Adapter(slow: true)))
        let done = expectation(description: "只取消一次")
        cancelled.success({ XCTFail() }, failure: { error in
            XCTAssertEqual(error.kind, .cancelled)
            done.fulfill()
        })
        cancelled.cancel()
        cancelled.cancel()
        await fulfillment(of: [done], timeout: 1)
        do { try await api.request(.init(path: "/reject", requestAdapter: Reject())).success(); XCTFail() }
        catch { XCTAssertTrue(error is CryoFailure) }
        _ = api.request(.init(path: "/automatic"))
        try await Task.sleep(nanoseconds: 150_000_000)
        let counts = try await stats()
        XCTAssertEqual(counts["/automatic"].int, 1)
        XCTAssertNil(counts["/cancel"].int)
        XCTAssertNil(counts["/reject"].int)
    }

    func testPerHandlerNotificationsAndLogging() async throws {
        let global = Events(), independent = Events()
        let api = client {
            $0.duplicatePolicy = .share
            $0.failureHandler = .init(onFailure: { global.add($0.kind.rawValue) })
        }
        let quiet = api.request(.init(path: "/fail", failureHandler: .silent))
        let a = api.request(.init(path: "/fail"))
        let b = api.request(.init(path: "/fail"))
        let c = api.request(.init(path: "/fail", failureHandler: .init(onFailure: { independent.add($0.message) })))
        _ = try await quiet.rawJSON()
        for item in [quiet, a, a, b, c] {
            do { try await item.success(); XCTFail() }
            catch let error as CryoFailure { XCTAssertEqual(error.businessCode, 77) }
        }
        XCTAssertEqual(global.lines, ["business"])
        XCTAssertEqual(independent.lines.count, 1)
        #if DEBUG
        XCTAssertEqual(logs.lines.count, 1)
        #endif
        _ = try? await api.request(.init(path: "/fail")).data()
        XCTAssertEqual(global.lines.count, 2)
        let counts = try await stats()
        XCTAssertEqual(counts["/fail"].int, 2)
    }

    func testLaterDecodeErrorsAndMapOptional() async throws {
        let api = client { $0.logging.level = .error }
        let result = api.request(.init(path: "/profile"))
        let empty: String? = try await result.map { $0["missing"].string }
        XCTAssertNil(empty)
        XCTAssertTrue(logs.lines.isEmpty)
        do { _ = try await result.jsonModel(parser: { $0["missing"].string }); XCTFail() }
        catch let failure as CryoFailure { XCTAssertEqual(failure.kind, .decoding) }
        _ = try? await result.model(Int.self, keyPath: "user.name")
        do { _ = try await result.map { _ -> String in throw URLError(.cannotDecodeRawData) }; XCTFail() }
        catch let failure as CryoFailure { XCTAssertEqual(failure.kind, .decoding) }
        let name = try await result.map { $0["user"]["name"].stringValue }
        XCTAssertEqual(name, "小明")
        #if DEBUG
        let request = try await result.underlyingRequest()
        XCTAssertEqual(logs.lines.filter { $0.contains("📥") }.count, 1)
        XCTAssertTrue(logs.lines.allSatisfy { $0.contains(request.id.uuidString) })
        XCTAssertTrue(logs.lines[1].contains("user.name"))
        #endif
    }

    private struct Card: CryoJSONParseable {
        let name: String
        init?(json: JSON) {
            guard let name = json["name"].string else { return nil }
            self.name = name
        }
    }

    private struct Dual: Decodable, CryoJSONParseable {
        let name: String
        init?(json: JSON) { name = "manual" }
    }

    func testModelOverloadsLegacyLiteralPathsAndCallbacks() async throws {
        let result = client().request(.init(path: "/profile"))
        let card = try await result.model(Card.self, keyPath: "list.0")
        let dual = try await result.model(Dual.self, keyPath: "user")
        let list = try await result.models(Dual.self, keyPath: "list")
        let old = try await result.jsonModel(Dual.self, keyPath: "user")
        let literal = try await result.map { $0["user.name"].stringValue }
        XCTAssertEqual([card.name, dual.name, list[0].name, old.name, literal], ["小明", "小明", "小明", "manual", "字面字段"])
        let callbacks = expectation(description: "主线程回调")
        callbacks.expectedFulfillmentCount = 4
        result.models(Card.self, keyPath: "list") { XCTAssertEqual($0.count, 1); callbacks.fulfill() }
        result.model(Dual.self, keyPath: "user") { XCTAssertEqual($0.name, "小明"); callbacks.fulfill() }
        result.models(Dual.self, keyPath: "list") { XCTAssertEqual($0[0].name, "小明"); callbacks.fulfill() }
        result.map({ $0["user"]["id"].int }) { XCTAssertEqual($0, 1); callbacks.fulfill() }
        await fulfillment(of: [callbacks], timeout: 2)
    }

    func testSuccessWithoutBusinessDataAndEmptyHTTP() async throws {
        let api = client()
        for path in ["/null", "/missing"] { try await api.request(.init(path: path)).success() }
        for path in ["/empty", "/bad", "/fail"] {
            do { try await api.request(.init(path: path)).success(); XCTFail(path) }
            catch { XCTAssertTrue(error is CryoFailure) }
        }
        try await api.request(.init(path: "/empty", responseConfig: .raw)).success()
    }

    func testLargeListParsingThreads() async throws {
        struct Row: Decodable {
            let name: String
            init(from decoder: Decoder) throws {
                if Thread.isMainThread { XCTFail("主线程解码") }
                name = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .name)
            }
            enum CodingKeys: CodingKey { case name }
        }
        let api = client {
            $0.logging.level = .off
            $0.responseConfig = CryoResponseConfiguration(extractData: { json, _ in
                XCTAssertFalse(Thread.isMainThread)
                return Result { try json["data"].rawData() }
            }, isSuccess: { json in XCTAssertFalse(Thread.isMainThread); return json["code"].int == 200 })
        }
        let result = api.request(.init(path: "/large"))
        let done = expectation(description: "回主队列")
        let start = ProcessInfo.processInfo.systemUptime
        result.models(Row.self, keyPath: "list") { rows in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(rows.count, 20000)
            print("Cryo 20000 rows: \(ProcessInfo.processInfo.systemUptime - start)s")
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 15)
        let count = try await result.map { json in
            XCTAssertFalse(Thread.isMainThread)
            return json["list"].count
        }
        XCTAssertEqual(count, 20000)
    }


    @MainActor func testRefreshPreparesAgainAndMultipartDoesNotResendOnDecodeFailure() async throws {
        let auth = CryoSession { _ in "new" }
        try auth.login(token: "old")
        let events = Events()
        let api = client { $0.authSession = auth; $0.requestAdapter = Adapter(events: events); $0.duplicatePolicy = .share }
        try await api.request(.init(path: "/refresh")).success()
        XCTAssertEqual(events.lines.count, 2)
        try auth.login(token: "old")
        let disk = folder.appendingPathComponent("a.txt")
        try Data("from-disk".utf8).write(to: disk)
        let file = CryoUploadFile(data: Data("file-only-secret".utf8), fileName: "b.txt")
        let result = api.upload(.init(path: "/refresh-upload"), files: [file, .init(fileURL: disk)],
                                query: ["channel": "ios"], parameters: ["title": "avatar"])
        let channel = try await result.model(String.self, keyPath: "query")
        XCTAssertEqual(channel, "channel=ios")
        let form = try await result.model(Bool.self, keyPath: "form")
        XCTAssertTrue(form)
        XCTAssertEqual(events.lines.count, 4)
        do { _ = try await result.model(Card.self); XCTFail() }
        catch let error as CryoFailure { XCTAssertEqual(error.kind, .decoding) }
        try await result.success()
        try auth.login(token: "old")
        let local = try await api.download(.init(path: "/refresh-file", method: .get),
                                           destination: folder.appendingPathComponent("file")).file()
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.path))
        let counts = try await stats()
        for path in ["/refresh", "/refresh-upload", "/refresh-file"] { XCTAssertEqual(counts[path].int, 2) }
        for secret in ["file-only-secret", "from-disk", "signature-only-secret", "Bearer old", "Bearer new"] {
            XCTAssertFalse(logs.lines.joined().contains(secret))
        }
    }

    /// 两个源复用业务配置和会话，独立发送、统一刷新，各自管理队列。 Two origins share rules and refresh credentials but keep separate requests and queues.
    @MainActor func testTwoServicesShareRulesAndOneRefresh() async throws {
        let refreshes = Events()
        let auth = CryoSession { _ in
            refreshes.add("refresh")
            return "new"
        }
        try auth.login(token: "old")
        let failures = Events()
        let users = client {
            $0.authSession = auth
            $0.requestAdapter = Adapter(tenant: "shop")
            $0.failureHandler = .init(onFailure: { failures.add($0.message) })
        }
        var configuration = users.getConfiguration()
        configuration.baseURL = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")
        let orders = CryoRequest(configuration: configuration)
        let first = users.request(.init(path: "/refresh-users", method: .get))
        let second = orders.request(.init(path: "/refresh-orders", method: .get))
        for result in [first, second] {
            let body = try await result.json()
            XCTAssertEqual(body["tenant"].string, "shop")
            XCTAssertEqual(body["number"].int, 2)
            XCTAssertTrue(body["authorized"].boolValue)
        }
        XCTAssertEqual(refreshes.lines, ["refresh"])
        XCTAssertTrue(failures.lines.isEmpty)
        XCTAssertFalse(try users.downloadManager(identifier: "files") === orders.downloadManager(identifier: "files"))

        // 只复用解析和错误处理，公共客户端不继承登录态或签名。 Share only parsing and error handling. The public client has no credentials or signature.
        let publicAPI = CryoRequest {
            $0.baseURL = configuration.baseURL
            $0.responseConfig = configuration.responseConfig
            $0.failureHandler = configuration.failureHandler
            $0.sendToken = false
        }
        let body = try await publicAPI.request(.init(path: "/public", method: .get)).json()
        XCTAssertFalse(body["authorized"].boolValue)
        XCTAssertEqual(body["tenant"].string, "")
        for api in [orders, publicAPI] {
            do {
                try await api.request(.init(path: "/fail")).success()
                XCTFail("应触发公共业务失败处理")
            } catch let failure as CryoFailure {
                XCTAssertEqual(failure.businessCode, 77)
            }
        }
        XCTAssertEqual(failures.lines, ["服务提示", "服务提示"])
        XCTAssertTrue(auth.isLoggedIn)
    }

    @MainActor func testForeignTransfersAndRedirectAreIsolated() async throws {
        let auth = CryoSession()
        try auth.login(token: "secret")
        let api = client { $0.authSession = auth; $0.requestAdapter = Adapter() }
        let other = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")
        let file = CryoUploadFile(data: Data([1]), fileName: "a.txt")
        let uploaded = try await api.upload(.init(path: other + "/upload", useBaseURL: false), file: file).json()
        XCTAssertFalse(uploaded["authorized"].boolValue)
        XCTAssertEqual(uploaded["app"].string, "")
        XCTAssertEqual(uploaded["tenant"].string, "")
        let destination = folder.appendingPathComponent("document")
        for url in [base + "/redirect", other + "/foreign401"] {
            do { _ = try await api.download(URL(string: url)!, destination: destination).file(); XCTFail() }
            catch { XCTAssertTrue(error is CryoFailure) }
        }
        XCTAssertTrue(auth.isLoggedIn)
        let counts = try await stats()
        XCTAssertNil(counts["/foreign"].int)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testDownloadsJSONErrorsCollisionsAndCancellation() async throws {
        let api = client()
        let destination = folder.appendingPathComponent("real.json")
        let json = CryoEndpoint(path: "/fail", method: .get)
        let saved = try await api.download(json, parameters: ["page": 1], destination: destination).file()
        let original = try Data(contentsOf: saved)
        let content = try JSON(data: original)
        XCTAssertEqual(content["data"]["query"].string, "page=1")
        for path in ["/fail", "/bad"] {
            do {
                _ = try await api.download(.init(path: path, method: .get), destination: destination, validateJSON: true).file()
                XCTFail()
            } catch let error as CryoFailure { XCTAssertEqual(error.message, "服务提示") }
        }
        do { _ = try await api.download(json, destination: destination).file(); XCTFail() }
        catch { XCTAssertEqual(try Data(contentsOf: saved), original) }
        let endpoint = CryoEndpoint(path: "/file", method: .get)
        let url = folder.appendingPathComponent("file")
        let task = api.download(endpoint, destination: url)
        task.pause()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(task.request?.isSuspended == true)
        task.resume()
        let file = try await task.file()
        XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, 4194304)
        let cancel = api.download(endpoint, destination: folder.appendingPathComponent("cancel"))
        try await Task.sleep(nanoseconds: 60_000_000)
        cancel.cancel()
        do { _ = try await cancel.file(); XCTFail() }
        catch let failure as CryoFailure { XCTAssertEqual(failure.kind, .cancelled) }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["file", "real.json"])
    }

    @MainActor func testManagerIdentityLimitsStrictFailuresAndAccountSwitch() async throws {
        struct Record: Decodable { let number: Int }
        let auth = CryoSession()
        try auth.login(token: "one")
        let api = client { $0.authSession = auth }
        let endpoint = CryoEndpoint(path: "/slow-upload")
        let uploads = try api.uploadManager(endpoint, identifier: "u", model: Record.self, maxConcurrentUploads: 1)
        XCTAssertTrue(uploads === (try api.uploadManager(endpoint, identifier: "u", model: Record.self, maxConcurrentUploads: 1)))
        XCTAssertThrowsError(try api.uploadManager(endpoint, identifier: "u", model: Card.self))
        XCTAssertThrowsError(try api.uploadManager(.init(path: "/different"), identifier: "u", model: Record.self))
        let files = [CryoUploadFile(data: Data([1]), fileName: "x")]
        let a = await uploads.addTask(files: files)
        let b = await uploads.addTask(files: files)
        await uploads.startTask(id: a)
        await uploads.startTask(id: b)
        try await Task.sleep(nanoseconds: 60_000_000)
        try auth.login(token: "two")
        try await Task.sleep(nanoseconds: 300_000_000)
        let first = await uploads.getTask(id: a)
        let second = await uploads.getTask(id: b)
        XCTAssertEqual(first?.model?.number, 1)
        XCTAssertEqual(second?.state, .failed)
        let downloads = try api.downloadManager(identifier: "d", maxConcurrentDownloads: 1)
        XCTAssertFalse(downloads === (try client().downloadManager(identifier: "d", maxConcurrentDownloads: 1)))
        XCTAssertThrowsError(try api.downloadManager(identifier: "d", maxConcurrentDownloads: 2))
        let ids = await downloads.batchDownload(pathsOrURLs: ["/slow-a", "/slow-b"], destinationFolder: folder)
        try await Task.sleep(nanoseconds: 450_000_000)
        let completed = await downloads.completedTasks()
        XCTAssertEqual(completed.count, ids.count)
        let stats = try await stats()
        XCTAssertEqual(stats["peak"].int, 1)
        XCTAssertEqual(stats["/slow-upload"].int, 1)
        let old = CryoUploadManager<Card>(uploadURL: URL(string: base + "/wrong")!, interceptor: CryoDefaultInterceptor())
        let new = try api.uploadManager(.init(path: "/wrong"), identifier: "bad", model: Card.self)
        for queue in [old, new] {
            let id = await queue.addTask(files: files)
            await queue.startTask(id: id)
            try await Task.sleep(nanoseconds: 150_000_000)
            let failed = await queue.getTask(id: id)
            XCTAssertEqual(failed?.failure?.kind, .decoding)
            XCTAssertEqual(failed?.state, .failed)
        }
    }

    @MainActor func testSharedSilentFailureStillNotifiesActiveSessionOnce() async throws {
        for path in ["/denied", "/fail"] {
            let auth = CryoSession()
            try auth.login(token: "one")
            let notified = expectation(description: path)
            notified.assertForOverFulfill = true
            let api = client {
                $0.authSession = auth
                $0.duplicatePolicy = .share
                $0.failureHandler = .init(expiredBusinessCodes: [77], onSessionExpired: { _ in
                    XCTAssertFalse(auth.isLoggedIn)
                    notified.fulfill()
                }, onFailure: { _ in XCTFail("失效不应重复提示") })
            }
            let quiet = api.request(.init(path: path, failureHandler: .silent))
            let first = try await quiet.underlyingRequest()
            let active = api.request(.init(path: path))
            let second = try await active.underlyingRequest()
            XCTAssertTrue(first === second)
            _ = try? await quiet.success()
            _ = try? await active.success()
            _ = try? await active.json()
            await fulfillment(of: [notified], timeout: 1)
        }
    }

    @MainActor func testAccountChangeDuringPreparationAndQueueResume() async throws {
        let auth = CryoSession()
        try auth.login(token: "one")
        let api = client { $0.authSession = auth }
        let waiting = api.request(.init(path: "/changed", requestAdapter: Adapter(slow: true)))
        let manager = try api.downloadManager(identifier: "account")
        let id = await manager.addTask(pathOrURL: "/private", destination: folder.appendingPathComponent("private"))
        try auth.login(token: "two")
        await manager.startTask(id: id)
        do { try await waiting.success(); XCTFail() }
        catch let error as CryoFailure { XCTAssertEqual(error.kind, .cancelled) }
        try await Task.sleep(nanoseconds: 80_000_000)
        let task = await manager.getTaskInfo(id: id)
        XCTAssertEqual(task?.state, .failed)
        let counts = try await stats()
        XCTAssertNil(counts["/changed"].int)
        XCTAssertNil(counts["/private"].int)
    }

    func testInvalidConfigurationAndUnknownAccount() async throws {
        final class CustomTokens: CryoDefaultTokenManager, @unchecked Sendable {}
        let api = client { $0.tokenManager = CustomTokens() }
        XCTAssertThrowsError(try api.downloadManager(identifier: "custom"))
        XCTAssertThrowsError(try api.uploadManager(.init(path: "/unsafe"), identifier: "custom", model: Card.self))
        let file = CryoUploadFile(data: Data([1]), fileName: "one")
        for endpoint in [CryoEndpoint(path: "/unsafe", method: .get), .init(path: "/unsafe", encoding: .json)] {
            do { try await api.upload(endpoint, file: file).success(); XCTFail() }
            catch { XCTAssertTrue(error is CryoFailure) }
        }
        do { _ = try await api.download(.init(path: "/unsafe")).file(); XCTFail() }
        catch { XCTAssertTrue(error is CryoFailure) }
        let counts = try await stats()
        XCTAssertNil(counts["/unsafe"].int)
    }

    func testConcurrentReadersCancelIndependentlyOverHTTP() async throws {
        let api = client { $0.duplicatePolicy = .share }
        let endpoint = CryoEndpoint(path: "/slow-public", method: .get, requestAdapter: Adapter())
        let results = (0..<24).map { _ in api.request(endpoint) }
        var ids = Set<UUID>()
        for item in results { ids.insert(try await item.underlyingRequest().id) }
        XCTAssertEqual(ids.count, 1)
        let local = expectation(description: "局部回调只结束一次")
        local.expectedFulfillmentCount = 12
        for item in results.prefix(12) {
            item.success({ XCTFail() }, failure: {
                XCTAssertEqual($0.kind, .cancelled)
                local.fulfill()
            })
            item.cancel()
            item.cancel()
        }
        await fulfillment(of: [local], timeout: 1)
        for item in results.suffix(12) { try await item.success() }
        let counts = try await stats()
        XCTAssertEqual(counts["/slow-public"].int, 1)
    }

    func testPreparingCannotCrossOriginOrIgnoreCancellation() async throws {
        struct Redirect: CryoRequestAdapter {
            func adapt(_ request: URLRequest) async throws -> URLRequest {
                var changed = request
                changed.url = URL(string: request.url!.absoluteString.replacingOccurrences(of: "127.0.0.1", with: "localhost"))
                return changed
            }
        }
        struct Late: CryoRequestAdapter {
            func adapt(_ request: URLRequest) async throws -> URLRequest {
                try? await Task.sleep(nanoseconds: 90_000_000)
                return request
            }
        }
        let api = client()
        do { try await api.request(.init(path: "/redirected", requestAdapter: Redirect())).success(); XCTFail() }
        catch { XCTAssertTrue(error is CryoFailure) }
        let pending = api.request(.init(path: "/late", requestAdapter: Late()))
        let reader = Task { try await pending.success() }
        try await Task.sleep(nanoseconds: 20_000_000)
        reader.cancel()
        do { try await reader.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let counts = try await stats()
        XCTAssertNil(counts["/late"].int)
        XCTAssertNil(counts["/redirected"].int)
    }
}
#endif
