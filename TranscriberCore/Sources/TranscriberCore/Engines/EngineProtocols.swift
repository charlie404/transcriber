import Foundation

// MARK: - Sorties des moteurs

/// Mot horodaté produit par la reconnaissance vocale (ASR-04, ASR-06).
public struct TranscribedWord: Sendable, Hashable, Codable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double

    public init(text: String, start: Double, end: Double, confidence: Double = 1) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

public struct TranscriptionOutput: Sendable, Hashable, Codable {
    public var text: String
    public var words: [TranscribedWord]
    public var language: String?
    public var confidence: Double

    public init(text: String, words: [TranscribedWord], language: String? = nil, confidence: Double = 1) {
        self.text = text
        self.words = words
        self.language = language
        self.confidence = confidence
    }
}

/// Segment attribué à un locuteur par la diarisation (DIA-01).
public struct DiarizedSegment: Sendable, Hashable, Codable {
    public var speakerLabel: String
    public var start: Double
    public var end: Double
    public var quality: Double
    public var embedding: [Float]

    public init(
        speakerLabel: String, start: Double, end: Double, quality: Double = 1,
        embedding: [Float] = []
    ) {
        self.speakerLabel = speakerLabel
        self.start = start
        self.end = end
        self.quality = quality
        self.embedding = embedding
    }

    public var duration: Double { max(0, end - start) }
}

// MARK: - Options

/// Paramètres de diarisation exposés dans l'interface (DIA-02, DIA-03, SET-03).
public struct DiarizationOptions: Sendable, Hashable, Codable {
    /// Nombre de locuteurs attendu, nil pour détection automatique.
    public var numberOfSpeakers: Int?
    public var minSpeakers: Int?
    public var maxSpeakers: Int?
    /// Seuil de regroupement : plus haut = moins de locuteurs distincts.
    public var clusteringThreshold: Double
    /// Durée minimale d'un tour de parole conservé, en secondes.
    public var minDurationOn: Double
    /// Silence en deçà duquel deux segments voisins sont recollés.
    public var minDurationOff: Double

    public static let `default` = DiarizationOptions()

    public init(
        numberOfSpeakers: Int? = nil,
        minSpeakers: Int? = nil,
        maxSpeakers: Int? = nil,
        clusteringThreshold: Double = 0.6,
        minDurationOn: Double = 0.2,
        minDurationOff: Double = 0.5
    ) {
        self.numberOfSpeakers = numberOfSpeakers
        self.minSpeakers = minSpeakers
        self.maxSpeakers = maxSpeakers
        self.clusteringThreshold = clusteringThreshold
        self.minDurationOn = minDurationOn
        self.minDurationOff = minDurationOff
    }
}

// MARK: - Protocoles

/// Abstraction du moteur de transcription : l'implémentation est interchangeable
/// (Parakeet, Whisper…) sans toucher au reste de l'application.
public protocol TranscriptionEngine: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    func prepare() async throws
    /// - Parameters:
    ///   - audioURL: fichier WAV normalisé 16 kHz mono produit par le prétraitement.
    ///   - language: code ISO de la langue à imposer, nil pour laisser le modèle décider.
    func transcribe(
        audioURL: URL,
        language: String?,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput
    /// Re-transcrit un extrait isolé, hors du contexte qui l'entoure.
    ///
    /// Sert à réparer un passage suspect : soumis seul, un fragment court échappe aux
    /// jointures de fenêtres qui font dériver les modèles autorégressifs.
    func transcribeExcerpt(samples: [Float], language: String?) async throws -> TranscriptionOutput

    func release() async
}

/// Abstraction du moteur de diarisation. Garder ce protocole permet de remplacer
/// l'implémentation si un moteur plus précis se confirme au banc d'essai.
public protocol DiarizationEngine: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    func prepare() async throws
    /// - Parameter audioURL: fichier WAV normalisé 16 kHz mono produit par le prétraitement.
    func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment]
    func release() async
}
