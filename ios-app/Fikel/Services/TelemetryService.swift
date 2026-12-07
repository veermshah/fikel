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
                    enqueue(payload)
                }
            }
        } else {
            // keep server-side order: older offline events must arrive first
            enqueue(payload)
            Task { await flushPending() }
        }
    }

    private var pendingCount: Int { (try? context.fetchCount(FetchDescriptor<PendingEvent>())) ?? 0 }

    private func enqueue(_ payload: EventPayload) {
        context.insert(PendingEvent(payload))
        try? context.save()
    }

    func flushPending() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while true {
            let pending = (try? context.fetch(FetchDescriptor<PendingEvent>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
            guard !pending.isEmpty else { return }
            do {
                try await api.sendEvents(pending.map(\.payload))
                pending.forEach(context.delete)
                try? context.save()
            } catch {
                return // still offline; keep them for next time
            }
        }
    }
}
