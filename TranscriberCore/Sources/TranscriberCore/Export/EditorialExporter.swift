import Foundation

/// Exports vers les logiciels de montage (EXP-10).
public enum EditorialExporter {

    /// Final Cut Pro XML : chaque tour de parole devient un marqueur nommé sur le plan.
    public static func finalCutXML(_ document: TranscriptDocument, frameRate: Int = 25) -> String {
        let duration = max(document.duration, 0.001)
        let name = escape(document.recording.title)
        let assetId = "r2"
        let formatId = "r1"

        // Un attribut `src` FCPXML est un URI : un « # », un « ? » ou un « % » dans le nom
        // du rush couperait le chemin à l'import et rendrait le plan hors ligne. L'échappement
        // XML reste nécessaire par-dessus, `absoluteString` laissant « & » littéral.
        let source = escape(document.recording.sourceURL.absoluteString)

        var markers = ""
        for segment in document.segments {
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName ?? "-"
            let value = escape(
                String(
                    format: NSLocalizedString(
                        "export.speakerPrefix", bundle: .module, value: "%@: ", comment: ""), speaker)
                    + String(segment.text.prefix(120)))
            markers += """
                \n                    <marker start="\(rational(segment.start, frameRate: frameRate))" duration="\(rational(max(segment.duration, 1.0 / Double(frameRate)), frameRate: frameRate))" value="\(value)"/>
                """
        }

        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE fcpxml>
            <fcpxml version="1.9">
              <resources>
                <format id="\(formatId)" name="FFVideoFormat1080p\(frameRate)" frameDuration="1/\(frameRate)s" width="1920" height="1080"/>
                <asset id="\(assetId)" name="\(name)" start="0s" duration="\(rational(duration, frameRate: frameRate))" hasAudio="1" audioSources="1">
                  <media-rep kind="original-media" src="\(source)"/>
                </asset>
              </resources>
              <library>
                <event name="\(name)">
                  <project name="\(name)">
                    <sequence format="\(formatId)" duration="\(rational(duration, frameRate: frameRate))">
                      <spine>
                        <asset-clip ref="\(assetId)" name="\(name)" start="0s" duration="\(rational(duration, frameRate: frameRate))">\(markers)
                        </asset-clip>
                      </spine>
                    </sequence>
                  </project>
                </event>
              </library>
            </fcpxml>
            """
    }

    /// Marqueurs Adobe Premiere Pro, au format tabulé accepté à l'import.
    public static func premiereMarkers(_ document: TranscriptDocument, frameRate: Double = 25)
        -> String
    {
        var lines = ["Marker Name\tDescription\tIn\tOut\tDuration\tMarker Type"]
        for segment in document.segments {
            let speaker = markerCell(document.speaker(id: segment.speakerId)?.resolvedName ?? "-")
            let text = markerCell(segment.text)
            lines.append(
                [
                    speaker,
                    text,
                    timecode(segment.start, frameRate: frameRate),
                    timecode(segment.end, frameRate: frameRate),
                    timecode(segment.duration, frameRate: frameRate),
                    "Comment",
                ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Utilitaires

    /// Final Cut exprime le temps en fraction rationnelle de la cadence.
    static func rational(_ seconds: Double, frameRate: Int) -> String {
        let frames = Int((seconds * Double(frameRate)).rounded())
        return "\(frames * (600 / frameRate))/600s"
    }

    static func timecode(_ seconds: Double, frameRate: Double) -> String {
        let total = max(0, seconds)
        let hours = Int(total) / 3600
        let minutes = (Int(total) % 3600) / 60
        let secs = Int(total) % 60
        let frames = Int((total - floor(total)) * frameRate)
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, secs, frames)
    }

    /// Un marqueur Premiere tient sur une ligne tabulée : une tabulation ou une fin de
    /// ligne venue d'un texte édité à la main casserait la structure du fichier. « \r\n »
    /// passe en premier, sinon les passes suivantes produiraient deux espaces.
    static func markerCell(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
