import Foundation
import UniformTypeIdentifiers

/// Formats acceptés à l'import (IMP-02, IMP-03).
public enum MediaFormats {

    public static let audioExtensions: Set<String> = [
        "mp3", "wav", "m4a", "aac", "flac", "ogg", "oga", "opus", "aiff", "aif", "aifc",
        "wma", "caf", "mp2", "amr", "3gp", "m4b",
    ]

    public static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "ts", "mts", "m2ts",
        "mpg", "mpeg", "vob", "ogv", "3g2",
    ]

    /// Conteneurs qu'AVFoundation ne sait pas ouvrir : ils passent par FFmpeg.
    public static let requiresFFmpeg: Set<String> = [
        "mkv", "avi", "webm", "wmv", "flv", "ogg", "oga", "opus", "ogv", "wma", "vob", "amr",
    ]

    public static func kind(for url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        if audioExtensions.contains(ext) { return .audio }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }

    public static func isSupported(_ url: URL) -> Bool {
        kind(for: url) != nil
    }

    public static var allExtensions: [String] {
        Array(audioExtensions.union(videoExtensions)).sorted()
    }

    /// Types utilisables dans un panneau d'ouverture ou une cible de dépôt.
    public static var contentTypes: [UTType] {
        var types: [UTType] = [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .aiff, .mpeg4Audio]
        for ext in allExtensions {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return Array(Set(types))
    }
}
