import Foundation
import UniformTypeIdentifiers

/// Formats acceptés à l'import (IMP-02, IMP-03).
public enum MediaFormats {

    public static let audioExtensions: Set<String> = [
        "mp3", "wav", "m4a", "aac", "flac", "ogg", "oga", "opus", "aiff", "aif", "aifc",
        "wma", "caf", "mp2", "amr", "3gp", "m4b", "m4r", "mka",
    ]

    public static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "ts", "mts", "m2ts",
        "mpg", "mpeg", "vob", "ogv", "3g2",
    ]

    /// Conteneurs qu'AVFoundation n'ouvre pas de façon sûre sur toutes les versions de macOS :
    /// le lecteur ne les confie pas à AVPlayer, et l'import les fait passer par FFmpeg.
    public static let requiresFFmpeg: Set<String> = [
        "mkv", "mka", "avi", "webm", "wmv", "flv", "ogg", "oga", "opus", "ogv", "wma", "vob",
        "amr",
    ]

    /// Parmi eux, ceux qu'AVFoundation décode sur un système récent.
    ///
    /// Mesuré sur macOS 27 : OGG, OGA, Opus et VOB se décodent entièrement par AVFoundation,
    /// et étaient pourtant refusés faute de FFmpeg. L'inspection essaie donc AVFoundation
    /// d'abord pour ceux-là, FFmpeg ne servant qu'en repli.
    public static let readableByAVFoundationOnRecentSystems: Set<String> = [
        "ogg", "oga", "opus", "vob", "amr",
    ]

    /// Conteneurs qu'AVFoundation refuse souvent (MPEG-PS, MPEG-TS) : quand il échoue et que
    /// FFmpeg manque, c'est FFmpeg qu'il faut nommer, pas un fichier abîmé.
    static let oftenNeedFFmpeg: Set<String> = ["mpg", "mpeg", "ts", "mts", "m2ts"]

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
    ///
    /// Uniquement ceux des extensions prises en charge : les types génériques « audio » et
    /// « vidéo » laissaient choisir un .mxf, un .ape ou un .m4p que l'import écartait ensuite
    /// sans un mot. Le type est demandé dans la famille audiovisuelle, sans quoi « ts » peut
    /// désigner du TypeScript sur un Mac de développeur.
    public static var contentTypes: [UTType] {
        var seen: Set<String> = []
        var types: [UTType] = []
        for ext in allExtensions {
            let type = UTType(filenameExtension: ext, conformingTo: .audiovisualContent)
            guard let type, seen.insert(type.identifier).inserted else { continue }
            types.append(type)
        }
        return types
    }
}
