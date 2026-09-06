import SwiftUI
import TranscriberCore

/// Vue chronologique : forme d'onde et bandes colorées par locuteur, cliquable (DIA-10).
struct TimelineView: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    let duration: Double

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let scale = duration > 0 ? width / duration : 0

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawWaveform(context: context, size: size)
                    drawSpeakerBands(context: context, size: size, scale: scale)
                }

                // Tête de lecture
                Rectangle()
                    .fill(Color.primary)
                    .frame(width: 1.5)
                    .offset(x: min(max(0, playback.currentTime * scale), width))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard scale > 0 else { return }
                        playback.seek(to: min(max(0, value.location.x / scale), duration))
                    }
            )
        }
        .background(Color.primary.opacity(0.03))
        .accessibilityElement()
        .accessibilityLabel("Speaker turn timeline")
        .accessibilityValue(
            "Position \(TranscriptExporter.timecode(playback.currentTime, includeMilliseconds: false)) of \(TranscriptExporter.timecode(duration, includeMilliseconds: false))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: playback.skip(by: 5)
            case .decrement: playback.skip(by: -5)
            @unknown default: break
            }
        }
    }

    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        let peaks = document.waveform
        guard !peaks.isEmpty else { return }
        let waveHeight = size.height * 0.55
        let midY = waveHeight / 2
        var path = Path()
        let step = size.width / CGFloat(peaks.count)
        for (index, peak) in peaks.enumerated() {
            let x = CGFloat(index) * step
            let amplitude = CGFloat(peak) * midY * 0.92
            path.move(to: CGPoint(x: x, y: midY - amplitude))
            path.addLine(to: CGPoint(x: x, y: midY + amplitude))
        }
        context.stroke(path, with: .color(.secondary.opacity(0.55)), lineWidth: max(0.5, step * 0.8))
    }

    private func drawSpeakerBands(context: GraphicsContext, size: CGSize, scale: CGFloat) {
        let bandTop = size.height * 0.62
        let bandHeight = size.height * 0.3
        for segment in document.segments {
            let x = CGFloat(segment.start) * scale
            let width = max(1, CGFloat(segment.duration) * scale)
            let color = SpeakerPalette.color(
                for: document.speaker(id: segment.speakerId)?.colorIndex ?? 0)
            let rect = CGRect(x: x, y: bandTop, width: width, height: bandHeight)
            context.fill(
                Path(roundedRect: rect, cornerRadius: 1.5),
                with: .color(color.opacity(segment.speakerQuality < 0.5 ? 0.45 : 0.85)))
        }
    }
}
