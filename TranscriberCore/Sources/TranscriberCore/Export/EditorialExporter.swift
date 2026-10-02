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

    /// Marqueurs pour Adobe Premiere Pro, dans un XML Final Cut Pro 7 (`xmeml`).
    ///
    /// Premiere Pro n'importe aucune liste de marqueurs : son export de marqueurs (CSV, HTML)
    /// ne se relit pas, et l'import d'un fichier tabulé est une demande encore ouverte sur
    /// le forum d'Adobe. Il importe en revanche un XML Final Cut Pro 7 par Fichier ▸
    /// Importer, et Adobe documente qu'il en garde les marqueurs de séquence. Le fichier
    /// produit est donc une séquence qui porte le média sur sa piste et un marqueur par
    /// segment : le locuteur en nom, le texte en commentaire, la durée du segment en durée.
    public static func premiereXML(_ document: TranscriptDocument, frameRate: Int = 25)
        -> String
    {
        let total = max(1, frames(document.duration, frameRate: frameRate, rounding: .up))
        let title = escape(document.recording.title)
        let fileName = escape(document.recording.sourceURL.lastPathComponent)
        let isVideo = document.recording.mediaKind == .video
        // La bibliothèque ne retient pas le nombre de canaux du fichier : deux, celui d'un
        // fichier stéréo, est écrit faute de mieux. L'effet d'une valeur fausse sur l'import
        // n'a pas pu être vérifié, faute de Premiere sur la machine de développement.
        let channels = 2
        let rate = """
            <rate><timebase>\(frameRate)</timebase><ntsc>FALSE</ntsc></rate>
            """

        // Le fichier n'est décrit qu'une fois ; la seconde piste y renvoie par son
        // identifiant, la forme que prévoit le format xmeml pour un média réutilisé.
        let fileDefinition = """
            <file id="file-1">
                              <name>\(fileName)</name>
                              <pathurl>\(escape(pathURL(for: document.recording.sourcePath)))</pathurl>
                              \(rate)
                              <duration>\(total)</duration>
                              <media>\(isVideo ? "<video></video>" : "")<audio><channelcount>\(channels)</channelcount></audio></media>
                            </file>
            """

        func clip(id: String, mediaType: String, file: String) -> String {
            """
                      <track>
                          <clipitem id="\(id)">
                            <name>\(fileName)</name>
                            <duration>\(total)</duration>
                            \(rate)
                            <start>0</start>
                            <end>\(total)</end>
                            <in>0</in>
                            <out>\(total)</out>
                            \(file)
                            <sourcetrack><mediatype>\(mediaType)</mediatype><trackindex>1</trackindex></sourcetrack>
                          </clipitem>
                        </track>
            """
        }

        let videoTrack =
            isVideo ? clip(id: "clipitem-1", mediaType: "video", file: fileDefinition) : ""
        let audioTrack = clip(
            id: "clipitem-2", mediaType: "audio",
            file: isVideo ? "<file id=\"file-1\"/>" : fileDefinition)

        var markers = ""
        for segment in document.segments {
            let start = frames(segment.start, frameRate: frameRate, rounding: .toNearestOrAwayFromZero)
            let end = max(
                start + 1,
                frames(segment.end, frameRate: frameRate, rounding: .toNearestOrAwayFromZero))
            let speaker = document.speaker(id: segment.speakerId)?.resolvedName ?? ""
            markers += """

                    <marker>
                      <comment>\(escape(markerCell(segment.text)))</comment>
                      <name>\(escape(markerCell(speaker)))</name>
                      <in>\(start)</in>
                      <out>\(end)</out>
                    </marker>
                """
        }

        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE xmeml>
            <xmeml version="4">
              <sequence id="sequence-1">
                <name>\(title)</name>
                <duration>\(total)</duration>
                \(rate)
                <timecode>
                  \(rate)
                  <string>00:00:00:00</string>
                  <frame>0</frame>
                  <displayformat>NDF</displayformat>
                </timecode>
                <media>
                  <video>
                    <format>
                      <samplecharacteristics>
                        \(rate)
                        <width>1920</width>
                        <height>1080</height>
                        <pixelaspectratio>square</pixelaspectratio>
                      </samplecharacteristics>
                    </format>
            \(videoTrack)
                  </video>
                  <audio>
                    <numOutputChannels>2</numOutputChannels>
                    <format>
                      <samplecharacteristics>
                        <depth>16</depth>
                        <samplerate>48000</samplerate>
                      </samplecharacteristics>
                    </format>
            \(audioTrack)
                  </audio>
                </media>\(markers)
              </sequence>
            </xmeml>
            """
    }

    // MARK: - Utilitaires

    /// Final Cut exprime le temps en fraction rationnelle de la cadence.
    static func rational(_ seconds: Double, frameRate: Int) -> String {
        let frames = Int((seconds * Double(frameRate)).rounded())
        return "\(frames * (600 / frameRate))/600s"
    }

    static func frames(
        _ seconds: Double, frameRate: Int, rounding: FloatingPointRoundingRule
    ) -> Int {
        Int((max(0, seconds) * Double(frameRate)).rounded(rounding))
    }

    /// Adresse d'un fichier sous la forme des fichiers xmeml, `file://localhost/…`, chemin
    /// encodé en pourcentage : un « # » ou une espace dans le nom du rush couperait sinon
    /// l'adresse, et le média ne serait pas retrouvé.
    static func pathURL(for path: String) -> String {
        let absolute = URL(fileURLWithPath: path).absoluteString
        guard absolute.hasPrefix("file://") else { return absolute }
        return "file://localhost" + absolute.dropFirst("file://".count)
    }

    /// Un marqueur tient sur une ligne : une tabulation ou une fin de ligne venue d'un texte
    /// édité à la main y serait gardée telle quelle par certains logiciels et pas par
    /// d'autres. « \r\n » passe en premier, sinon les passes suivantes produiraient deux
    /// espaces.
    static func markerCell(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    static func escape(_ text: String) -> String {
        TranscriptExporter.escapeXML(text)
    }
}
