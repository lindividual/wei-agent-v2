import AgentCore
import Foundation

private final class BlockingProviderResult: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Result<ModelReply, Error>?

  func store(_ result: Result<ModelReply, Error>) {
    lock.withLock { self.result = result }
  }

  var value: Result<ModelReply, Error>? {
    lock.withLock { result }
  }
}

extension Provider {
  /// Only for the reference harness's synchronous loop; product code must use async `complete`.
  func completeBlocking(messages: [ChatMessage],
                        onTextDelta: (@Sendable (String) -> Void)?,
                        onReasoningDelta: (@Sendable (String) -> Void)?,
                        onNotice: (@Sendable (String) -> Void)?) throws -> ModelReply {
    let semaphore = DispatchSemaphore(value: 0)
    let result = BlockingProviderResult()
    Task.detached { [self] in
      defer { semaphore.signal() }
      do {
        result.store(.success(try await self.complete(
          messages: messages,
          onTextDelta: onTextDelta,
          onReasoningDelta: onReasoningDelta,
          onNotice: onNotice
        )))
      } catch {
        result.store(.failure(error))
      }
    }
    semaphore.wait()
    switch result.value {
    case let .success(reply): return reply
    case let .failure(error): throw error
    case nil: throw ProviderError.malformed("no result")
    }
  }
}
