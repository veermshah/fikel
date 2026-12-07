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
        Task {
            do {
                try await api.sendEvents([payload])
                await flushPending()
            } catch {
                context.insert(PendingEvent(payload))
                try? context.save()
            }
        }
    }

    func flushPending() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        let pending = (try? context.fetch(FetchDescriptor<PendingEvent>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        guard !pending.isEmpty else { return }
        do {
            try await api.sendEvents(pending.map(\.payload))
            pending.forEach(context.delete)
            try? context.save()
        } catch {
            // still offline; keep them for next time
        }
    }
}
