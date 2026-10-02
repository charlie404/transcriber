import Foundation
import GRDB

// MARK: - Enumerations

/// Disposition des canaux d'un enregistrement.
public enum ChannelMode: String, Codable, Sendable, CaseIterable {
    /// Un mixage ordinaire : toutes les voix partagent les mêmes canaux.
    case mixed
    /// Chaque canal porte une source distincte (micro à gauche, système à droite, ou
    /// enregistreur multipiste). Chaque voie est alors diarisée séparément, pour que
    /// l'écho d'une source dans l'autre ne fusionne pas deux personnes (REC-03, DIA-13).
    case separatedSources

    public var label: String {
        switch self {
        case .mixed:
            return NSLocalizedString(
                "channelMode.mixed", bundle: .module, value: "Mixed", comment: "")
        case .separatedSources:
            return NSLocalizedString(
                "channelMode.separatedSources", bundle: .module,
                value: "Separate Sources per Channel", comment: "")
        }
    }
}

/// Nature du média importé.
public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case audio
    case video
}

/// Étapes du pipeline, dans l'ordre. Sert aussi de point de reprise (IMP-12).
public enum ProcessingStage: String, Codable, Sendable, CaseIterable, Comparable {
    case imported
    case normalized
    case diarized
    case transcribed
    case merged
    case completed

    private var rank: Int {
        switch self {
        case .imported: return 0
        case .normalized: return 1
        case .diarized: return 2
        case .transcribed: return 3
        case .merged: return 4
        case .completed: return 5
        }
    }

    public static func < (lhs: ProcessingStage, rhs: ProcessingStage) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// État global d'un enregistrement dans la bibliothèque.
public enum RecordingStatus: String, Codable, Sendable {
    case pending
    case processing
    case done
    case failed
    case cancelled

    // Ajout du lot C2 (traitement). Un fichier muet, ou de musique, se terminait en échec
    // avec un message moteur en anglais, ou en « terminé » sans aucun segment, que le volet
    // affichait « Pas encore transcrit » en invitant à relancer pour le même résultat. Ni
    // l'un ni l'autre n'est vrai : le traitement a abouti et n'a trouvé personne. La colonne
    // est un texte libre, la valeur nouvelle ne demande aucune migration.
    /// Traitement mené à son terme sans aucune parole trouvée : ni mot ni tour de parole.
    case noSpeech
}

// MARK: - Recording

public struct Recording: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "recording"

    public var id: Int64?
    /// Chemin d'origine du fichier, tel que choisi par l'utilisateur.
    public var sourcePath: String
    /// Signet de sécurité (security-scoped bookmark) permettant de rouvrir le fichier en sandbox.
    public var sourceBookmark: Data?
    /// SHA-256 partiel du fichier, utilisé pour détecter les doublons.
    public var checksum: String?
    public var title: String
    public var duration: Double
    public var mediaKind: MediaKind
    public var fileFormat: String
    public var importedAt: Date
    /// Moment de la prise de son, lu dans le conteneur ou donné par la capture. Distinct de
    /// `importedAt` : un entretien de mars classé en septembre reste un entretien de mars.
    public var recordedAt: Date?
    public var language: String?
    public var asrModel: String?
    public var diarizationModel: String?
    public var status: RecordingStatus
    public var stage: ProcessingStage
    public var errorMessage: String?
    public var folderId: Int64?
    /// Copie normalisée 16 kHz mono dans l'espace de travail, supprimable (PRI-02).
    public var normalizedAudioPath: String?
    /// Nombre de locuteurs imposé par l'utilisateur, nil = automatique.
    public var forcedSpeakerCount: Int?
    public var clusteringThreshold: Double?
    public var notes: String?
    /// Fichier écrit par l'export automatique, pour le réécrire au lieu d'en semer un second
    /// à chaque renommage.
    public var exportedNotePath: String?
    public var channelMode: ChannelMode
    /// Piste audio retenue dans un conteneur qui en porte plusieurs (version originale et
    /// doublage, par exemple). Zero designe la premiere piste.
    public var audioTrackIndex: Int

    public init(
        id: Int64? = nil,
        sourcePath: String,
        sourceBookmark: Data? = nil,
        checksum: String? = nil,
        title: String,
        duration: Double = 0,
        mediaKind: MediaKind = .audio,
        fileFormat: String = "",
        importedAt: Date = Date(),
        recordedAt: Date? = nil,
        language: String? = nil,
        asrModel: String? = nil,
        diarizationModel: String? = nil,
        status: RecordingStatus = .pending,
        stage: ProcessingStage = .imported,
        errorMessage: String? = nil,
        folderId: Int64? = nil,
        normalizedAudioPath: String? = nil,
        forcedSpeakerCount: Int? = nil,
        clusteringThreshold: Double? = nil,
        notes: String? = nil,
        exportedNotePath: String? = nil,
        channelMode: ChannelMode = .mixed,
        audioTrackIndex: Int = 0
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.sourceBookmark = sourceBookmark
        self.checksum = checksum
        self.title = title
        self.duration = duration
        self.mediaKind = mediaKind
        self.fileFormat = fileFormat
        self.importedAt = importedAt
        self.recordedAt = recordedAt
        self.language = language
        self.asrModel = asrModel
        self.diarizationModel = diarizationModel
        self.status = status
        self.stage = stage
        self.errorMessage = errorMessage
        self.folderId = folderId
        self.normalizedAudioPath = normalizedAudioPath
        self.forcedSpeakerCount = forcedSpeakerCount
        self.clusteringThreshold = clusteringThreshold
        self.notes = notes
        self.exportedNotePath = exportedNotePath
        self.channelMode = channelMode
        self.audioTrackIndex = audioTrackIndex
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Date à afficher et sur laquelle trier : celle de l'enregistrement quand on la
    /// connaît, sinon celle de l'import.
    public var effectiveDate: Date { recordedAt ?? importedAt }

    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }
    public var normalizedAudioURL: URL? { normalizedAudioPath.map { URL(fileURLWithPath: $0) } }
}

// MARK: - Speaker

/// Locuteur détecté dans un enregistrement donné. `personId` le relie à la bibliothèque de voix.
public struct Speaker: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "speaker"

    public var id: Int64?
    public var recordingId: Int64
    /// Identifiant renvoyé par le moteur de diarisation ("Speaker 1", "S3"…).
    public var engineLabel: String
    /// Nom affiché, modifiable par l'utilisateur (DIA-05).
    public var displayName: String
    /// Vrai dès que l'utilisateur a nommé ce locuteur, ou qu'il a été reconnu dans la
    /// bibliothèque de voix. Tant que c'est faux, l'étiquette affichée est recalculée dans
    /// la langue de l'interface plutôt que figée à celle du traitement.
    public var isNamed: Bool
    public var personId: Int64?
    /// Index dans la palette de couleurs (DIA-04).
    public var colorIndex: Int
    /// Empreinte moyenne du locuteur sur ce fichier, sert à l'appariement (VOX-02).
    public var embedding: Data?
    public var speakingTime: Double

    public init(
        id: Int64? = nil,
        recordingId: Int64,
        engineLabel: String,
        displayName: String,
        isNamed: Bool = false,
        personId: Int64? = nil,
        colorIndex: Int = 0,
        embedding: Data? = nil,
        speakingTime: Double = 0
    ) {
        self.id = id
        self.recordingId = recordingId
        self.engineLabel = engineLabel
        self.displayName = displayName
        self.isNamed = isNamed
        self.personId = personId
        self.colorIndex = colorIndex
        self.embedding = embedding
        self.speakingTime = speakingTime
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var embeddingVector: [Float]? {
        get { embedding.flatMap { VectorCodec.decode($0) } }
        set { embedding = newValue.map { VectorCodec.encode($0) } }
    }

    /// Vrai si ce locuteur porte une empreinte exploitable par la bibliothèque de voix.
    ///
    /// Un locuteur créé par une scission n'en a pas, et l'enrôler ne ferait reconnaître
    /// personne : l'interface doit le savoir avant de promettre une reconnaissance.
    public var hasVoicePrint: Bool { !(embeddingVector ?? []).isEmpty }

    /// Nom à afficher : celui choisi par l'utilisateur, sinon une étiquette par défaut
    /// rendue dans la langue courante.
    public var resolvedName: String {
        isNamed ? displayName : SpeakerNaming.defaultName(forColorIndex: colorIndex)
    }
}

/// Étiquettes par défaut des locuteurs, toujours rendues dans la langue de l'interface.
public enum SpeakerNaming {
    public static func defaultName(forColorIndex index: Int) -> String {
        String(
            format: NSLocalizedString(
                "speaker.defaultName", bundle: .module, value: "Speaker %d", comment: ""),
            index + 1)
    }

    /// Compose un nom d'affichage à partir des colonnes renvoyées par une requête.
    public static func resolve(displayName: String, isNamed: Bool, colorIndex: Int) -> String {
        isNamed ? displayName : defaultName(forColorIndex: colorIndex)
    }
}

// MARK: - Segment

public struct Segment: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "segment"

    public var id: Int64?
    public var recordingId: Int64
    public var speakerId: Int64?
    public var start: Double
    public var end: Double
    public var text: String
    public var averageConfidence: Double
    /// Score de qualité d'attribution renvoyé par la diarisation (DIA-15).
    public var speakerQuality: Double
    /// Vrai quand un autre locuteur parle en même temps sur ce passage (DIA-12).
    public var hasOverlap: Bool
    /// Vrai quand de la parole a été détectée sans qu'aucun mot n'ait pu être reconnu (ASR-12).
    public var isInaudible: Bool
    public var orderIndex: Int
    /// Vrai quand l'utilisateur a relu ce passage : il l'a corrigé, ou l'a marqué comme relu.
    ///
    /// Sans cet état, la file de relecture ne se vidait jamais : aucune correction ne touchait
    /// les indicateurs qui y font entrer un passage, et rien ne disait ce qu'il restait à voir.
    public var isReviewed: Bool

    public init(
        id: Int64? = nil,
        recordingId: Int64,
        speakerId: Int64? = nil,
        start: Double,
        end: Double,
        text: String,
        averageConfidence: Double = 1.0,
        speakerQuality: Double = 1.0,
        hasOverlap: Bool = false,
        isInaudible: Bool = false,
        orderIndex: Int = 0,
        isReviewed: Bool = false
    ) {
        self.id = id
        self.recordingId = recordingId
        self.speakerId = speakerId
        self.start = start
        self.end = end
        self.text = text
        self.averageConfidence = averageConfidence
        self.speakerQuality = speakerQuality
        self.hasOverlap = hasOverlap
        self.isInaudible = isInaudible
        self.orderIndex = orderIndex
        self.isReviewed = isReviewed
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var duration: Double { max(0, end - start) }
}

// MARK: - Word

public struct Word: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "word"

    public var id: Int64?
    public var segmentId: Int64
    public var start: Double
    public var end: Double
    public var text: String
    public var confidence: Double
    public var orderIndex: Int

    public init(
        id: Int64? = nil,
        segmentId: Int64,
        start: Double,
        end: Double,
        text: String,
        confidence: Double = 1.0,
        orderIndex: Int = 0
    ) {
        self.id = id
        self.segmentId = segmentId
        self.start = start
        self.end = end
        self.text = text
        self.confidence = confidence
        self.orderIndex = orderIndex
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - Person (bibliothèque de voix)

public struct Person: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "person"

    public var id: Int64?
    public var name: String
    public var notes: String?
    public var createdAt: Date

    public init(id: Int64? = nil, name: String, notes: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.notes = notes
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct VoiceEmbedding: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "voiceEmbedding"

    public var id: Int64?
    public var personId: Int64
    public var vector: Data
    public var sourceRecordingId: Int64?
    public var duration: Double
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        personId: Int64,
        vector: Data,
        sourceRecordingId: Int64? = nil,
        duration: Double = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.personId = personId
        self.vector = vector
        self.sourceRecordingId = sourceRecordingId
        self.duration = duration
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var floats: [Float] { VectorCodec.decode(vector) ?? [] }
}

// MARK: - Organisation

public struct Folder: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "folder"

    public var id: Int64?
    public var name: String
    public var parentId: Int64?
    public var createdAt: Date

    public init(id: Int64? = nil, name: String, parentId: Int64? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct Tag: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "tag"

    public var id: Int64?
    public var name: String
    public var colorIndex: Int

    public init(id: Int64? = nil, name: String, colorIndex: Int = 0) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct RecordingTag: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "recordingTag"

    public var recordingId: Int64
    public var tagId: Int64

    public init(recordingId: Int64, tagId: Int64) {
        self.recordingId = recordingId
        self.tagId = tagId
    }
}

public enum AnnotationKind: String, Codable, Sendable, CaseIterable {
    case bookmark
    case highlight
    case comment
    /// Découpage en chapitres ou sections (EDI-09).
    case chapter

    public var label: String {
        switch self {
        case .bookmark:
            return NSLocalizedString(
                "annotation.bookmark", bundle: .module, value: "Bookmark", comment: "")
        case .highlight:
            return NSLocalizedString(
                "annotation.highlight", bundle: .module, value: "Highlight", comment: "")
        case .comment:
            return NSLocalizedString(
                "annotation.comment", bundle: .module, value: "Comment", comment: "")
        case .chapter:
            return NSLocalizedString(
                "annotation.chapter", bundle: .module, value: "Chapter", comment: "")
        }
    }

    public var symbolName: String {
        switch self {
        case .bookmark: return "bookmark"
        case .highlight: return "highlighter"
        case .comment: return "text.bubble"
        case .chapter: return "list.bullet.indent"
        }
    }
}

public struct Annotation: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "annotation"

    public var id: Int64?
    public var recordingId: Int64
    public var kind: AnnotationKind
    public var start: Double
    public var end: Double?
    public var text: String
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        recordingId: Int64,
        kind: AnnotationKind = .bookmark,
        start: Double,
        end: Double? = nil,
        text: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.recordingId = recordingId
        self.kind = kind
        self.start = start
        self.end = end
        self.text = text
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Résumé d'un enregistrement, persisté et modifiable.
///
/// `isEdited` distingue le texte rendu par le modèle de celui que l'utilisateur a retouché :
/// régénérer par-dessus un résumé retravaillé demande une confirmation, sinon un clic
/// distrait efface un travail.
public struct RecordingSummary: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "recordingSummary"

    public var recordingId: Int64
    public var text: String
    public var isEdited: Bool
    public var updatedAt: Date

    public init(
        recordingId: Int64, text: String, isEdited: Bool = false, updatedAt: Date = Date()
    ) {
        self.recordingId = recordingId
        self.text = text
        self.isEdited = isEdited
        self.updatedAt = updatedAt
    }
}

/// Trace d'une correction manuelle de la transcription.
///
/// Un retraitement remplace segments, mots et locuteurs : ce registre dit, avant de le
/// lancer, ce qu'il emporterait. Une ligne par geste de l'utilisateur, insérée par l'opération
/// elle-même et retirée par son annulation, si bien qu'une correction défaite ne compte plus.
public struct ManualEdit: Codable, Identifiable, Hashable, Sendable, FetchableRecord,
    MutablePersistableRecord
{
    public static let databaseTableName = "manualEdit"

    /// Nature de la correction. Les valeurs sont écrites en base : elles ne suivent aucune langue.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case text
        case speakerName
        case speakerMerge
        case speakerSplit
        case reassignment
        case segmentSplit
        case segmentMerge
        case personLink
        case review
    }

    public var id: Int64?
    public var recordingId: Int64
    public var kind: Kind
    public var createdAt: Date

    public init(id: Int64? = nil, recordingId: Int64, kind: Kind, createdAt: Date = Date()) {
        self.id = id
        self.recordingId = recordingId
        self.kind = kind
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Fil de discussion tenu sur un enregistrement (LLM-07).
///
/// Une question isolée se suffisait à elle-même ; un échange, non. Garder les fils permet de
/// revenir sur ce qu'on a demandé la semaine passée, et surtout de poser la question suivante
/// sans réexpliquer la précédente, ce qui est le propre d'une conversation.
public struct Conversation: Codable, Hashable, Sendable, Identifiable, FetchableRecord,
    MutablePersistableRecord
{
    public static let databaseTableName = "conversation"

    public var id: Int64?
    public var recordingId: Int64
    /// Intitulé du fil, tiré de la première question posée : c'est ce qui le rend
    /// reconnaissable dans une liste, sans rien demander de plus à l'utilisateur.
    public var title: String
    public var createdAt: Date
    /// Date du dernier message, qui commande l'ordre d'affichage.
    public var updatedAt: Date

    public init(
        id: Int64? = nil, recordingId: Int64, title: String = "", createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.recordingId = recordingId
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Intitulé tiré d'une question.
    ///
    /// Coupé sur un mot, jamais au milieu : « Que disent-ils du budget de la seconde… » se lit,
    /// « Que disent-ils du bud… » donne l'impression d'un texte abîmé. Les retours à la ligne
    /// deviennent des espaces, une question collée depuis un document en portant souvent.
    public static func title(from question: String, limit: Int = 48) -> String {
        let flattened = question
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flattened.count > limit else { return flattened }
        var cut = String(flattened.prefix(limit))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > 12 {
            cut = String(cut[..<space])
        }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Un tour de parole dans un fil.
public struct ChatMessage: Codable, Hashable, Sendable, Identifiable, FetchableRecord,
    MutablePersistableRecord
{
    public static let databaseTableName = "chatMessage"

    /// Qui parle. Les valeurs sont écrites en base : elles ne suivent aucune langue.
    public enum Role: String, Codable, Sendable, Hashable {
        case user
        case assistant
    }

    public var id: Int64?
    public var conversationId: Int64
    public var role: Role
    public var text: String
    public var createdAt: Date

    public init(
        id: Int64? = nil, conversationId: Int64, role: Role, text: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Empreinte sémantique d'un segment, pour la recherche par le sens (ORG-06).
public struct SegmentEmbedding: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "segmentEmbedding"

    public var segmentId: Int64
    public var recordingId: Int64
    public var vector: Data

    public init(segmentId: Int64, recordingId: Int64, vector: Data) {
        self.segmentId = segmentId
        self.recordingId = recordingId
        self.vector = vector
    }

    public var floats: [Float] { VectorCodec.decode(vector) ?? [] }
}

// MARK: - Points de reprise

/// Résultat intermédiaire persisté pour permettre la reprise après interruption (IMP-12).
public struct Checkpoint: Codable, Identifiable, Hashable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "checkpoint"

    public var id: Int64?
    public var recordingId: Int64
    public var stage: ProcessingStage
    public var payload: Data
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        recordingId: Int64,
        stage: ProcessingStage,
        payload: Data,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.recordingId = recordingId
        self.stage = stage
        self.payload = payload
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - Encodage des vecteurs

public enum VectorCodec {
    public static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func decode(_ data: Data) -> [Float]? {
        guard !data.isEmpty, data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self))
        }
    }

    /// Similarité cosinus, utilisée pour l'appariement à la bibliothèque de voix.
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    /// Moyenne normalisée d'un ensemble d'empreintes.
    public static func mean(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        var sum = [Float](repeating: 0, count: first.count)
        var used = 0
        for v in vectors where v.count == first.count {
            for i in 0..<v.count { sum[i] += v[i] }
            used += 1
        }
        guard used > 0 else { return [] }
        let inv = 1 / Float(used)
        return sum.map { $0 * inv }
    }
}

extension Annotation {

    /// Titre affiché d'un chapitre laissé sans titre propre.
    ///
    /// Le rang suit l'ordre d'affichage, pas l'identifiant, et le libellé est calculé au
    /// rendu : figé en base, il serait resté dans la langue d'interface du jour où le
    /// chapitre a été créé.
    public static func defaultChapterTitle(rank: Int) -> String {
        String(
            format: NSLocalizedString(
                "library.chapterTitle", bundle: .module, value: "Chapter %d", comment: ""),
            rank + 1)
    }
}
