import ActivityKit
import SwiftUI
import WidgetKit

@main
struct FikelActivity: Widget {
    private let accent = Color(red: 1, green: 0.34, blue: 0.46)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: context.state.symbol)
                    .font(.title).foregroundStyle(accent)
                    .frame(width: 52, height: 52)
                    .background(accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    song(context.state)
                    progress(context.state)
                }
            }
            .padding()
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.symbol).font(.title2).foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.center) { song(context.state) }
                DynamicIslandExpandedRegion(.bottom) {
                    progress(context.state).padding(.horizontal, 8)
                }
            } compactLeading: {
                Image(systemName: context.state.symbol).foregroundStyle(accent)
            } compactTrailing: {
                if context.state.playing && context.state.duration > 0 {
                    Text(timerInterval: context.state.started...context.state.end, countsDown: true)
                        .font(.caption.monospacedDigit()).frame(width: 44)
                } else {
                    Image(systemName: "music.note")
                }
            } minimal: {
                Image(systemName: context.state.symbol).foregroundStyle(accent)
            }
            .keylineTint(accent)
        }
    }

    private func song(_ state: PlaybackAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.headline).foregroundStyle(.white)
            Text(state.artist).font(.subheadline).foregroundStyle(.white.opacity(0.72))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progress(_ state: PlaybackAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.playing && state.duration > 0 {
                ProgressView(timerInterval: state.started...state.end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
            } else {
                ProgressView(value: min(state.elapsed / max(1, state.duration), 1))
            }
            if let next = state.next {
                Text("Up next · \(next)").font(.caption).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
            }
        }
        .tint(accent)
    }
}
