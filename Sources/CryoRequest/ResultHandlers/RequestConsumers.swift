import os
import Alamofire
import Foundation

/// 同一个结果的副本共用计数。回调式订阅持续到请求结束，异步订阅可以独立取消。
/// Copies of a result share a count. Callback subscribers live until completion and async readers cancel independently.
final class RequestConsumers: Sendable {
    /// 复用回调入口时，异步读取只登记一次。
    /// Register an async reader only once when reusing callback code.
    @TaskLocal static var registeringAsync = false
    /// 同一个结果的存活订阅数。
    /// Number of live readers for this result.
    private let count = OSAllocatedUnfairLock(initialState: 0)

    /// 回调订阅持续到请求结束，异步读取由调用方管理计数。
    /// Count callbacks for the request lifetime. Async readers manage their own count.
    func retainCallback() {
        if !Self.registeringAsync { acquire() }
    }

    /// 登记一个独立读取者。
    /// Register one independent reader.
    func acquire() {
        count.withLock { $0 += 1 }
    }

    /// 流式订阅无共享登记，最后一位取消直接停止底层传输。
    /// The last stream reader to cancel stops the underlying transfer.
    func release(_ request: Request, cancelled: Bool) {
        release(cancelled: cancelled) { request.cancel() }
    }

    /// 最后一位异步读取者取消时，释放该结果自己的订阅。
    /// Release this result’s subscription when its last async reader cancels.
    func release(cancelled: Bool, cancel: () -> Void) {
        let shouldCancel = count.withLock { count in
            count -= 1
            return cancelled && count == 0
        }
        if shouldCancel {
            cancel()
        }
    }
}

/// 取消与结果竞争同一个等待者。只转移一次所有权，因此 JSON 无需声明为 Sendable。
/// Cancellation and delivery compete for one waiter. Single ownership transfer keeps JSON local without Sendable conformance.
final class ResponseWaiter<Value>: Sendable {
    /// 保留一次读取的恢复点。
    /// Continuation for one read.
    private typealias Continuation = CheckedContinuation<Value, Error>
    /// 区分仍在等待和已被成功、失败或取消取走的恢复点。
    /// An empty slot means a result, failure or cancellation has claimed the waiter.
    private let slot = OSAllocatedUnfairLock<Continuation?>(initialState: nil)

    /// 原子取走恢复点，在锁外恢复任务。
    /// Claim the continuation atomically and resume outside the lock.
    private func take() -> Continuation? {
        slot.withLock { current in
            defer { current = nil }
            return current
        }
    }

    /// 将本次解析结果的所有权交给唯一的等待者。
    /// Transfer ownership of the decoded value to its only waiter.
    func yield(_ value: sending Value) { take()?.resume(returning: value) }
    /// 报告首次失败或取消，忽略迟到的结果。
    /// Report the first failure or cancellation and ignore late results.
    func finish(throwing error: Error) { take()?.resume(throwing: error) }

    /// 登记一次异步读取，在登记前后取消都能结束等待。
    /// Handle cancellation both before and after registering an async read.
    func wait(_ register: @Sendable (ResponseWaiter) -> Void) async throws -> sending Value {
        try await withTaskCancellationHandler { @Sendable in
            try await withCheckedThrowingContinuation { continuation in
                slot.withLock { $0 = continuation }
                // 若取消发生在登记之前，onCancel 尚无法取出 continuation。 Cancellation before registration cannot take a continuation from an empty slot.
                if Task.isCancelled { finish(throwing: CancellationError()) }
                else { register(self) }
            }
        } onCancel: {
            self.finish(throwing: CancellationError())
        }
    }
}

extension CryoResult {
    /// 每个订阅独立结束，忽略取消后到达的回调。
    /// End each subscription independently and ignore callbacks after cancellation.
    func awaitResponse<Value>(_ register: @Sendable (ResponseWaiter<Value>) -> Void) async throws -> sending Value {
        consumers.acquire()
        defer { consumers.release(cancelled: Task.isCancelled, cancel: cancel) }
        let value = try await ResponseWaiter<Value>().wait { waiter in
            RequestConsumers.$registeringAsync.withValue(true) { register(waiter) }
        }
        try Task.checkCancellation()
        return value
    }
}
