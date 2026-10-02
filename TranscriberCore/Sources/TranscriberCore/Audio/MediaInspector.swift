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
    /// Date déclarée par le conteneur, quand il en porte une : c'est le moment de la prise
    /// de son, sans rapport avec celui où le fichier est entré dans la bibliothèque.
    public let creationDate: Date?

    public init(
        url: URL, duration: Double, kind: MediaKind, fileFormat: String,
        audioTracks: [AudioTrackInfo], needsFFmpeg: Bool, creationDate: Date? = nil
    ) {
        self.url = url
        self.duration = duration
        self.kind = kind
        self.fileFormat = fileFormat
        self.audioTracks = audioTracks
        self.needsFFmpeg = needsFFmpeg
        self.creationDate = creationDate
    }
}

/// Lit les métadonnées d'un fichier média sans le décoder entièrement.
public enum MediaInspector {

    public static func inspect(_ url: URL) async throws -> MediaInfo {
        guard let kind = MediaFormats.kind(for: url) else {
            throw TranscriberError.unsupportedFile(url)
        }
        // Un fichier déplacé ou un disque débranché passait par AVFoundation puis par
        // ffprobe, et l'échec accusait FFmpeg ou se résumait à « code 1 ».
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TranscriberError.fileMissing(url)
        }
        let ext = url.pathExtension.lowercased()

        let ffmpegOnly = MediaFormats.requiresFFmpeg.subtracting(
            MediaFormats.readableByAVFoundationOnRecentSystems)
        if ffmpegOnly.contains(ext) {
            return try await inspectWithFFmpeg(url, kind: kind, fileFormat: ext)
        }

        do {
            return try await inspectWithAVFoundation(url, kind: kind, fileFormat: ext)
        } catch let error as TranscriberError {
            throw error
        } catch {
            // AVFoundation a refusé le conteneur : FFmpeg le lit peut-être. Sans FFmpeg, on
            // ne le nomme que pour un format qui en dépend. Pour un MP4 ou un WAV, c'est le
            // fichier qui est en cause, et réclamer FFmpeg faisait installer un outil inutile.
            guard FFmpegTool.isAvailable else {
                if MediaFormats.requiresFFmpeg.contains(ext)
                    || MediaFormats.oftenNeedFFmpeg.contains(ext)
                {
                    throw TranscriberError.ffmpegMissing(url)
                }
                throw TranscriberError.unreadableMedia(url, detail: nil)
            }
            return try await inspectWithFFmpeg(url, kind: kind, fileFormat: ext)
        }
    }

    private static func inspectWithFFmpeg(_ url: URL, kind: MediaKind, fileFormat: String)
        async throws -> MediaInfo
    {
        let probe = try await FFmpegTool.probe(url)
        guard !probe.audioTracks.isEmpty else { throw TranscriberError.noAudioTrack(url) }
        return MediaInfo(
            url: url, duration: probe.duration, kind: kind, fileFormat: fileFormat,
            audioTracks: probe.audioTracks, needsFFmpeg: true,
            creationDate: probe.creationDate)
    }

    private static func inspectWithAVFoundation(_ url: URL, kind: MediaKind, fileFormat: String)
        async throws -> MediaInfo
    {
        let asset = AVURLAsset(url: url)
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
        // `creationDate` d'AVFoundation couvre MP4, MOV et M4A : c'est la date écrite
        // par l'appareil, pas celle du fichier, qu'une copie remettrait à zéro.
        let created = try? await asset.load(.creationDate)?.load(.dateValue)
        return MediaInfo(
            url: url, duration: CMTimeGetSeconds(duration), kind: kind, fileFormat: fileFormat,
            audioTracks: infos, needsFFmpeg: false, creationDate: created ?? nil)
    }
}
