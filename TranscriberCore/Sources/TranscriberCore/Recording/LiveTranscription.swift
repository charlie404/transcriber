import Foundation

/// Tranche d'audio à transcrire en direct.
public struct LiveChunk: Sendable, Equatable {
    public let samples: [Float]
    /// Durée, en secondes, reprise de la fin de la tranche précédente.
    public let leadingOverlap: TimeInterval
    public let sampleRate: Double

    public init(samples: [Float], leadingOverlap: TimeInterval, sampleRate: Double) {
        self.samples = samples
        self.leadingOverlap = leadingOverlap
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval { Double(samples.count) / sampleRate }
}

/// Accumule les échantillons de la capture et les rend par tranches qui se recouvrent
/// légèrement, pour ne pas couper un mot entre deux passes du moteur.
public actor LiveAudioBuffer {

    /// Recouvrement entre deux tranches.
    public static let overlap: TimeInterval = 0.4

    private let sampleRate: Double
    private let overlap: TimeInterval
    private var samples: [Float] = []
    /// Trames de tête reprises de la tranche précédente.
    private var carried = 0

    public init(
        sampleRate: Double = RecordingSession.sampleRate,
        overlap: TimeInterval = LiveAudioBuffer.overlap
    ) {
        self.sampleRate = sampleRate
        self.overlap = overlap
    }

    public func append(_ values: [Float]) {
        samples.append(contentsOf: values)
    }

    /// Rend le tampon accumulé s'il dépasse la durée minimale, en gardant sa fin pour la
    /// tranche suivante.
    public func takeChunk(minimumSeconds: Double) -> LiveChunk? {
        guard samples.count >= Int(minimumSeconds * sampleRate), samples.count > carried else {
            return nil
        }
        let chunk = LiveChunk(
            samples: samples, leadingOverlap: Double(carried) / sampleRate,
            sampleRate: sampleRate)
        let keep = min(samples.count, Int(overlap * sampleRate))
        samples = Array(samples.suffix(keep))
        carried = keep
        return chunk
    }
}

/// Texte de la transcription en direct, assemblé tranche après tranche.
///
/// Chaque tranche reprend la fin de la précédente, et le texte des deux passes était mis
/// bout à bout : les mots de la zone commune apparaissaient deux fois. La zone est
/// désormais partagée en son milieu, d'après l'horodatage des mots : un mot appartient à la
/// tranche qui voit son centre de son côté. Les mots de fin de tranche restent provisoires
/// jusqu'à la suivante, qui les entend en entier. Sans horodatage, les mots répétés à la
/// jointure sont retirés en comparant les textes.
public struct LiveTranscript: Sendable, Equatable {

    private let overlap: TimeInterval
    private var committed: [String] = []
    /// Mots de la fin de la dernière tranche, dans la zone que la suivante reprendra.
    private var tail: [String] = []

    public init(overlap: TimeInterval = LiveAudioBuffer.overlap) {
        self.overlap = overlap
    }

    public var text: String { (committed + tail).joined(separator: " ") }

    public var isEmpty: Bool { committed.isEmpty && tail.isEmpty }

    public mutating func append(_ output: TranscriptionOutput, for chunk: LiveChunk) {
        guard !output.words.isEmpty else {
            appendText(output.text)
            return
        }
        let start = chunk.leadingOverlap / 2
        let end = chunk.duration - overlap / 2
        var body: [String] = []
        var newTail: [String] = []
        for word in output.words {
            let middle = (word.start + word.end) / 2
            // Avant le milieu de la zone commune : la tranche précédente l'a déjà rendu.
            guard middle >= start else { continue }
            if middle >= end { newTail.append(word.text) } else { body.append(word.text) }
        }
        // Une tranche qui reprend la précédente remplace ses mots provisoires ; sinon, rien
        // ne les remplacera et ils deviennent définitifs.
        if chunk.leadingOverlap <= 0 { committed.append(contentsOf: tail) }
        committed.append(contentsOf: body)
        tail = newTail
    }

    private mutating func appendText(_ text: String) {
        committed.append(contentsOf: tail)
        tail = []
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return }
        var repeated = 0
        for count in stride(from: min(4, words.count, committed.count), through: 1, by: -1) {
            let previous = committed.suffix(count).map(Self.normalized)
            if previous == words.prefix(count).map(Self.normalized) {
                repeated = count
                break
            }
        }
        // La version de la nouvelle passe l'emporte : elle a entendu la suite de la phrase,
        // et sa ponctuation en tient compte.
        committed.removeLast(repeated)
        committed.append(contentsOf: words)
    }

    private static func normalized(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
