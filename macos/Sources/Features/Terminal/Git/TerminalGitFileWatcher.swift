import CoreServices
import Foundation

/// Coalesces filesystem changes. The repository is always read through Git.
final class TerminalGitFileWatcher {
    private final class Delivery {
        let continuation: AsyncStream<Void>.Continuation

        init(_ continuation: AsyncStream<Void>.Continuation) {
            self.continuation = continuation
        }
    }

    let changes: AsyncStream<Void>
    private let stream: FSEventStreamRef
    private let delivery: Delivery

    init?(paths: [String]) {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let delivery = Delivery(continuation)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(delivery).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                return UnsafeRawPointer(Unmanaged<Delivery>.fromOpaque(pointer).retain().toOpaque())
            },
            release: { pointer in
                if let pointer { Unmanaged<Delivery>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(
            nil, { _, info, _, _, _, _ in
                if let info { Unmanaged<Delivery>.fromOpaque(info).takeUnretainedValue().continuation.yield() }
            }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags
        ) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
        self.changes = changes
        self.delivery = delivery
    }

    deinit {
        delivery.continuation.finish()
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
