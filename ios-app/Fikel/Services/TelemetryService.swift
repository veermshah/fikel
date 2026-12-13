import Foundation
import SwiftData

/// Sends implicit-feedback events (skips, completions, likes) and queues them in SwiftData while offline.
@MainActor
final class TelemetryService {
    private let api: APIClient
    private let context: ModelContext
    private var flushing = false

    init(api: APIClient, context: ModelContext) {
        self.api = api
        self.context = context
    }

    func record(_ type: String, track: Track, position: Double? = nil, duration: Double? = nil) {
        let payload = EventPayload(trackId: track.id, type: type, position: position, duration: duration, timestamp: .now, track: track.meta)
        if pendingCount == 0 && !flushing {
            Task {
                do {
                    try await api.sendEvents([payload])
                } catch {
                    if Self.isRetryable(error) { enqueue(payload) }
                }
            }
        } else {
            // keep server-side order: older offline events must arrive first
            enqueue(payload)
            Task { await flushPending() }
        }
    }

    private var pendingCount: Int { (try? context.fetchCount(FetchDescriptor<PendingEvent>())) ?? 0 }

    /// Network failures, auth problems and server errors are worth retrying; other 4xx responses are not.
    private static func isRetryable(_ error: Error) -> Bool {
        guard case let APIError.http(code, _) = error else { return true }
        return code >= 500 || [401, 403, 408, 429].contains(code)
    }

    private func enqueue(_ payload: EventPayload) {
        context.insert(PendingEvent(payload))
        try? context.save()
    }

    func flushPending() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while true {
            var descriptor = FetchDescriptor<PendingEvent>(sortBy: [SortDescriptor(\.timestamp)])
            descriptor.fetchLimit = 50
            let pending = (try? context.fetch(descriptor)) ?? []
            guard !pending.isEmpty else { return }
            do {
                try await api.sendEvents(pending.map(\.payload))
                pending.forEach(context.delete)
                try? context.save()
            } catch {
                guard !Self.isRetryable(error) else { return }
                if pending.count == 1 {
                    context.delete(pending[0])
                    try? context.save()
                    continue
                }

                // A rejected batch commits nothing. Retry in order to isolate invalid events.
                for event in pending {
                    do {
                        try await api.sendEvents([event.payload])
                    } catch {
                        if Self.isRetryable(error) { return }
                    }
                    context.delete(event)
                    try? context.save()
                }
            }
        }
    }
}
