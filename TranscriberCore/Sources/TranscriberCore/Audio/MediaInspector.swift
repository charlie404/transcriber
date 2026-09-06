import AVFoundation
import Foundation

/// Description d'une piste audio présente dans un conteneur (IMP-05).
public struct AudioTrackInfo: Sendable, Hashable, Identifiable {
    public let id: Int
    public let trackID: Int32
    public let languageCode: String?
    public let channelCount: Int
    public let sampleRate: Double
    public let title: String?

    public var displayName: String {
        var parts: [String] = []
        if let title, !title.isEmpty { parts.append(title) }
        if let languageCode { parts.append(languageCode.uppercased()) }
        parts.append(
            String(
                format: NSLocalizedString(
                    "audio.trackChannels", bundle: .module, value: "%d ch", comment: ""),
                channelCount))
        return parts.joined(separator: " · ")
    }
}

public struct MediaInfo: Sendable, Hashable {
    public let url: URL
    public let duration: Double
    public let kind: MediaKind
    public let fileFormat: String
    public let audioTracks: [AudioTrackInfo]
    /// Vrai quand seul FFmpeg peut décoder ce fichier.
    public let needsFFmpeg: Bool
}

/// Lit les métadonnées d'un fichier média sans le décoder entièrement.
public enum MediaInspector {

    public static func inspect(_ url: URL) async throws -> MediaInfo {
        guard let kind = MediaFormats.kind(for: url) else {
            throw TranscriberError.unsupportedFile(url)
        }
        let ext = url.pathExtension.lowercased()

        if MediaFormats.requiresFFmpeg.contains(ext) {
            let probe = try await FFmpegTool.probe(url)
            guard !probe.audioTracks.isEmpty else { throw TranscriberError.noAudioTrack(url) }
            return MediaInfo(
                url: url, duration: probe.duration, kind: kind, fileFormat: ext,
                audioTracks: probe.audioTracks, needsFFmpeg: true)
        }

        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard !tracks.isEmpty else { throw TranscriberError.noAudioTrack(url) }

            var infos: [AudioTrackInfo] = []
            for (index, track) in tracks.enumerated() {
                let descriptions = try await track.load(.formatDescriptions)
                var channels = 1
                var rate: Double = 44100
                if let desc = descriptions.first,
                    let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee
                {
                    channels = Int(asbd.mChannelsPerFrame)
                    rate = asbd.mSampleRate
                }
                let language = try? await track.load(.languageCode)
                infos.append(
                    AudioTrackInfo(
                        id: index, trackID: track.trackID, languageCode: language,
                        channelCount: channels, sampleRate: rate, title: nil))
            }
            return MediaInfo(
                url: url, duration: CMTimeGetSeconds(duration), kind: kind, fileFormat: ext,
                audioTracks: infos, needsFFmpeg: false)
        } catch let error as TranscriberError {
            throw error
        } catch {
            // AVFoundation a refusé le conteneur : on tente FFmpeg.
            let probe = try await FFmpegTool.probe(url)
            guard !probe.audioTracks.isEmpty else { throw TranscriberError.noAudioTrack(url) }
            return MediaInfo(
                url: url, duration: probe.duration, kind: kind, fileFormat: ext,
                audioTracks: probe.audioTracks, needsFFmpeg: true)
        }
    }
}
