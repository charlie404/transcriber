import SwiftUI
import TranscriberCore

/// Vue chronologique : forme d'onde et bandes colorées par locuteur, cliquable (DIA-10).
struct TimelineView: View {

    @Bindable var document: DocumentModel
    @Bindable var playback: PlaybackController
    /// Duree connue de l'enregistrement, avant que le lecteur ait charge la sienne.
    let recordingDuration: Double

    /// La duree reelle n'arrive qu'une fois l'element charge. La lire ici, et non chez
    /// l'appelant, evite qu'elle invalide tout le volet de detail : seule la chronologie
    /// depend d'elle.
    private var duration: Double { max(recordingDuration, playback.duration) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let scale = duration > 0 ? width / duration : 0

            ZStack(alignment: .topLeading) {
                TimelineBackdrop(
                    peaks: document.waveform, segments: document.segments,
                    speakers: document.speakers, scale: scale)
                    .equatable()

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
}

/// Fond de la chronologie : forme d'onde et bandes de locuteurs.
///
/// Vue distincte et comparable pour que le deplacement de la tete de lecture ne la redessine
/// pas : son trace compte un segment par echantillon de la forme d'onde, soit plusieurs
/// milliers, et il etait reconstruit a chaque battement d'horloge pendant la lecture. Les
/// tableaux viennent du document et ne changent pas d'un battement a l'autre, leur comparaison
/// est donc immediate.
private struct TimelineBackdrop: View, Equatable {

    let peaks: [Float]
    let segments: [Segment]
    let speakers: [Speaker]
    let scale: CGFloat

    nonisolated static func == (lhs: TimelineBackdrop, rhs: TimelineBackdrop) -> Bool {
        lhs.scale == rhs.scale && lhs.peaks == rhs.peaks && lhs.segments == rhs.segments
            && lhs.speakers == rhs.speakers
    }

    var body: some View {
        Canvas { context, size in
            drawWaveform(context: context, size: size)
            drawSpeakerBands(context: context, size: size)
        }
    }

    private func drawWaveform(context: GraphicsContext, size: CGSize) {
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

    private func drawSpeakerBands(context: GraphicsContext, size: CGSize) {
        let bandTop = size.height * 0.62
        let bandHeight = size.height * 0.3
        let colorIndexBySpeaker = Dictionary(
            uniqueKeysWithValues: speakers.compactMap { speaker in
                speaker.id.map { ($0, speaker.colorIndex) }
            })
        for segment in segments {
            let x = CGFloat(segment.start) * scale
            let width = max(1, CGFloat(segment.duration) * scale)
            let color = SpeakerPalette.color(
                for: segment.speakerId.flatMap { colorIndexBySpeaker[$0] } ?? 0)
            let rect = CGRect(x: x, y: bandTop, width: width, height: bandHeight)
            context.fill(
                Path(roundedRect: rect, cornerRadius: 1.5),
                with: .color(color.opacity(segment.speakerQuality < 0.5 ? 0.45 : 0.85)))
        }
    }
}
