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

    /// Le tour minimal vaut 0,5 s par défaut. Quand le réglage n'atteignait pas le moteur, le
    /// plancher effectif était d'une seconde ; mesuré sur trois réunions AMI, 0,5 s garde les
    /// répliques brèves (« oui », « d'accord ») sans dégrader aucune des trois : mots des tours
    /// de moins de 1,5 s bien attribués 26/33, 13/32 et 61/118 contre 22, 13 et 54, mots mal
    /// attribués 2,5, 3,5 et 5,5 % contre 2,7, 3,5 et 6,0 %. À 0,2 s, une réunion reculait.
    public init(
        numberOfSpeakers: Int? = nil,
        minSpeakers: Int? = nil,
        maxSpeakers: Int? = nil,
        clusteringThreshold: Double = 0.6,
        minDurationOn: Double = 0.5,
        minDurationOff: Double = 0.5
    ) {
        self.numberOfSpeakers = numberOfSpeakers
        self.minSpeakers = minSpeakers
        self.maxSpeakers = maxSpeakers
        self.clusteringThreshold = clusteringThreshold
        self.minDurationOn = minDurationOn
        self.minDurationOff = minDurationOff
    }

    /// Durée sous laquelle un tour de parole est écarté, telle que le diariseur l'applique et
    /// que l'aplatissement des tours superposés la reprend. Une seule source, pour que le
    /// réglage atteigne les deux endroits où il compte.
    public var minimumTurnDuration: Double { max(0, minDurationOn) }
}

/// Avancement rapporté par un moteur : la fraction faite, et le travail en cours quand
/// cette fraction ne peut pas avancer seule.
///
/// La diarisation ne publie rien entre la fin de la segmentation et la fin du regroupement
/// des voix : une centaine de secondes pour six heures d'audio, barre figée vers 42 %. Une
/// fraction seule ne peut pas dire « je travaille » pendant ce temps, une activité le peut.
public struct EngineProgress: Sendable, Hashable {
    public var fraction: Double
    public var activity: PipelineProgress.Activity?

    public init(fraction: Double, activity: PipelineProgress.Activity? = nil) {
        self.fraction = fraction
        self.activity = activity
    }
}

// MARK: - Protocoles

/// Abstraction du moteur de transcription : l'implémentation est interchangeable
/// (Parakeet, Whisper…) sans toucher au reste de l'application.
public protocol TranscriptionEngine: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    /// Vrai quand les modèles sont chargés : le prochain appel ne paiera ni chargement ni
    /// compilation. Le traitement s'en sert pour annoncer cette attente plutôt que de
    /// laisser la barre figée sur « Préparation » une trentaine de secondes.
    var isPrepared: Bool { get async }
    func prepare() async throws
    /// - Parameters:
    ///   - audioURL: fichier WAV normalisé 16 kHz mono produit par le prétraitement.
    ///   - language: code ISO de la langue à imposer, nil pour laisser le modèle décider.
    func transcribe(
        audioURL: URL,
        language: String?,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput
    /// Modèles du catalogue que ce moteur chargera, à installer avant sa préparation.
    ///
    /// Le traitement les télécharge sous une activité visible, avec leur avancement, avant de
    /// préparer le moteur. Vide pour un moteur qui ne lit pas le catalogue : dossier imposé,
    /// moteur d'essai. Déduire ces modèles du seul identifiant ne marcherait pas : un
    /// identifiant inconnu du catalogue désigne le modèle par défaut, qu'un tel moteur ne
    /// chargera jamais.
    var requiredModels: [ModelDescriptor] { get }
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
    var isPrepared: Bool { get async }
    /// Modèles du catalogue que ce moteur chargera (voir `TranscriptionEngine.requiredModels`).
    var requiredModels: [ModelDescriptor] { get }
    func prepare() async throws
    /// - Parameter audioURL: fichier WAV normalisé 16 kHz mono produit par le prétraitement.
    /// - Returns: les tours de parole, éventuellement superposés quand deux voix parlent en
    ///   même temps. Une liste vide dit qu'aucune parole n'a été trouvée : ce n'est pas une
    ///   erreur, un mémo de trois secondes peut porter du texte que la diarisation ne voit pas.
    func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> [DiarizedSegment]
    /// Même travail, avec l'activité en cours quand la fraction ne peut pas avancer.
    func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        report: @Sendable @escaping (EngineProgress) -> Void
    ) async throws -> [DiarizedSegment]
    func release() async
}

extension TranscriptionEngine {
    /// Un moteur qui ne sait pas le dire est tenu pour prêt : annoncer une préparation qui
    /// n'a pas lieu serait pire que ne rien annoncer.
    public var isPrepared: Bool {
        get async { true }
    }

    /// Un moteur qui ne déclare rien ne dépend pas du catalogue.
    public var requiredModels: [ModelDescriptor] { [] }
}

extension DiarizationEngine {
    public var isPrepared: Bool {
        get async { true }
    }

    public var requiredModels: [ModelDescriptor] { [] }

    public func diarize(
        audioURL: URL,
        options: DiarizationOptions,
        report: @Sendable @escaping (EngineProgress) -> Void
    ) async throws -> [DiarizedSegment] {
        try await diarize(
            audioURL: audioURL, options: options,
            progress: { report(EngineProgress(fraction: $0)) })
    }
}
