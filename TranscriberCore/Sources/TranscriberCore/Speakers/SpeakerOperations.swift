import Foundation
import GRDB

/// Correction manuelle de la transcription : locuteurs, segments, texte, rattachements aux
/// personnes, repères. C'est la partie du produit que l'utilisateur touche le plus : chaque
/// opération est atomique, instantanée, annulable et rétablissable (EDI-11).
public struct SpeakerOperations: Sendable {

    /// De quoi défaire une opération, puis la refaire.
    ///
    /// Le jeton garde les lignes touchées telles qu'elles étaient avant et après l'opération.
    /// Annuler rétablit l'état d'avant et rend le jeton inverse, qui rétablit l'état d'après :
    /// le rétablissement (⇧⌘Z) ne recalcule rien, il remet exactement ce qui avait été fait.
    ///
    /// Avant d'écrire, l'annulation vérifie que les lignes produites par l'opération existent
    /// toujours. Après un retraitement, elles ont disparu : annuler une fusion réinsérait alors
    /// des locuteurs sans segment, et annuler une scission réinjectait un segment de l'ancienne
    /// transcription dans la nouvelle.
    public struct UndoToken: Sendable {
        let before: RowSet
        let after: RowSet

        /// Vrai quand l'opération n'a rien changé : il n'y a rien à inscrire dans l'historique.
        public var isEmpty: Bool { before.isEmpty && after.isEmpty }

        /// Enregistrements touchés par l'opération.
        public var recordingIds: Set<Int64> { before.recordingIds.union(after.recordingIds) }

        static let empty = UndoToken(before: RowSet(), after: RowSet())
    }

    /// Destinataire des détails d'erreur. L'interface s'adresse à l'utilisateur et suit
    /// donc la langue choisie ; une frontière machine (le serveur MCP) répond toujours en
    /// anglais, car son texte ne doit pas changer avec la langue de l'interface.
    public enum ErrorAudience: Sendable {
        case interface
        case machine
    }

    public let store: LibraryStore
    /// Public visé par le détail des erreurs levées ici.
    public let errorAudience: ErrorAudience

    public init(store: LibraryStore, errorAudience: ErrorAudience = .interface) {
        self.store = store
        self.errorAudience = errorAudience
    }

    /// Détail d'erreur à deux visages, qui disent la même chose : le texte localisé pour
    /// l'interface, le texte anglais figé pour un agent.
    func detail(
        localized: @autoclosure () -> String, english: @autoclosure () -> String
    ) -> String {
        switch errorAudience {
        case .interface: return localized()
        case .machine: return english()
        }
    }

    func speakerNotFound(_ id: Int64) -> TranscriberError {
        .notFound(
            detail(
                localized: String(
                    format: NSLocalizedString(
                        "error.subject.speaker", bundle: .module, value: "speaker %lld",
                        comment: ""), id),
                english: "speaker \(id)"))
    }

    func segmentNotFound(_ id: Int64) -> TranscriberError {
        .notFound(
            detail(
                localized: String(
                    format: NSLocalizedString(
                        "error.subject.segment", bundle: .module, value: "segment %lld",
                        comment: ""), id),
                english: "segment \(id)"))
    }

    func personNotFound(_ id: Int64) -> TranscriberError {
        .notFound(
            detail(
                localized: String(
                    format: NSLocalizedString(
                        "error.subject.person", bundle: .module, value: "person %lld",
                        comment: ""), id),
                english: "person \(id)"))
    }

    func blankName() -> TranscriberError {
        .invalidOperation(
            detail(
                localized: NSLocalizedString(
                    "error.blankName", bundle: .module, value: "the name is empty", comment: ""),
                english: "the name is empty"))
    }

    func staleUndo() -> TranscriberError {
        .invalidOperation(
            detail(
                localized: NSLocalizedString(
                    "error.undoStale", bundle: .module,
                    value: "the transcript has changed since this correction, which can no longer be undone",
                    comment: ""),
                english: "the transcript has changed since this correction, which can no longer be undone"))
    }

    // MARK: - DIA-05 · Renommage global

    @discardableResult
    public func rename(speakerId: Int64, to name: String, personId: Int64? = nil) throws -> UndoToken
    {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Un nom fait d'espaces s'affichait comme un locuteur sans nom, et l'export écrivait
        // « [00:00]    : … ».
        guard !trimmed.isEmpty else { throw blankName() }
        return try store.database.write { db in
            guard var speaker = try Speaker.fetchOne(db, key: speakerId) else {
                throw speakerNotFound(speakerId)
            }
            if let personId, try !Person.exists(db, key: personId) {
                throw personNotFound(personId)
            }
            return try Self.capture(db, keys: RowKeys(speakers: [speakerId])) { keys in
                speaker.displayName = trimmed
                speaker.isNamed = true
                if let personId { speaker.personId = personId }
                try speaker.update(db)
                try Self.recordEdit(db, recordingId: speaker.recordingId, kind: .speakerName, into: &keys)
            }
        }
    }

    /// Renomme plusieurs locuteurs en une seule transaction.
    ///
    /// Une écriture par locuteur publierait autant de notifications d'observation, donc
    /// autant de réconciliations du volet de détail : c'est le poste le plus cher de cette
    /// vue, et nommer six locuteurs le paierait six fois. Une transaction unique ne le paie
    /// qu'une fois, et l'annulation redevient un seul ⌘Z.
    @discardableResult
    public func renameSpeakers(_ names: [Int64: String]) throws -> UndoToken {
        try store.database.write { db in
            var renamed: [Speaker] = []
            for (speakerId, name) in names {
                guard var speaker = try Speaker.fetchOne(db, key: speakerId) else { continue }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                speaker.displayName = trimmed
                speaker.isNamed = true
                renamed.append(speaker)
            }
            guard !renamed.isEmpty else { return UndoToken.empty }
            let keys = RowKeys(speakers: Set(renamed.compactMap(\.id)))
            return try Self.capture(db, keys: keys) { keys in
                for speaker in renamed { try speaker.update(db) }
                for recordingId in Set(renamed.map(\.recordingId)).sorted() {
                    try Self.recordEdit(db, recordingId: recordingId, kind: .speakerName, into: &keys)
                }
            }
        }
    }

    // MARK: - DIA-06 · Fusion de deux locuteurs détectés à tort comme distincts

    /// Fusionne des locuteurs dans un survivant.
    ///
    /// Le survivant hérite de l'identité connue quand il n'en a pas : fusionner « Locuteur 1 »
    /// et « Marie » donnait « Locuteur 1 » et coupait le lien vers la fiche de Marie. Quand
    /// plusieurs identités s'opposent, celle du survivant reste ; `preferredSurvivor(among:)`
    /// permet à l'interface de proposer le bon d'emblée, ou de demander.
    @discardableResult
    public func merge(speakerIds: [Int64], into survivorId: Int64, name: String? = nil) throws
        -> UndoToken
    {
        let absorbedIds = Set(speakerIds).subtracting([survivorId]).sorted()
        guard !absorbedIds.isEmpty else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.noSpeakerToMerge", bundle: .module, value: "no speaker to merge",
                        comment: ""),
                    english: "no speaker to merge"))
        }
        let forcedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let forcedName, forcedName.isEmpty { throw blankName() }

        return try store.database.write { db in
            guard var survivor = try Speaker.fetchOne(db, key: survivorId) else {
                throw speakerNotFound(survivorId)
            }
            let absorbed = try Speaker.fetchAll(db, keys: absorbedIds)
            if let missing = Set(absorbedIds).subtracting(absorbed.compactMap(\.id)).min() {
                throw speakerNotFound(missing)
            }
            // Les identifiants sont globaux : « Locuteur 1 » vaut 1 dans un fichier et 3 dans
            // un autre. Les confondre rattachait les segments d'un fichier à un locuteur de
            // l'autre, et le temps de parole de l'un dépassait la durée de son fichier.
            guard absorbed.allSatisfy({ $0.recordingId == survivor.recordingId }) else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.speakersFromSeveralRecordings", bundle: .module,
                            value: "the speakers belong to different recordings", comment: ""),
                        english: "the speakers belong to different recordings"))
            }
            let affected = try Segment.filter(absorbedIds.contains(Column("speakerId"))).fetchAll(db)
            let keys = RowKeys(
                speakers: Set([survivorId] + absorbedIds), segments: Set(affected.compactMap(\.id)))

            return try Self.capture(db, keys: keys) { keys in
                try db.execute(
                    sql: """
                        UPDATE segment SET speakerId = ?
                         WHERE speakerId IN (\(absorbedIds.map { _ in "?" }.joined(separator: ",")))
                        """,
                    arguments: StatementArguments([survivorId] + absorbedIds))

                // L'empreinte du survivant devient la moyenne des empreintes fusionnées.
                var vectors: [[Float]] = []
                var totalTime = survivor.speakingTime
                if let vector = survivor.embeddingVector { vectors.append(vector) }
                for speaker in absorbed {
                    if let vector = speaker.embeddingVector { vectors.append(vector) }
                    totalTime += speaker.speakingTime
                }
                if !vectors.isEmpty { survivor.embeddingVector = VectorCodec.mean(vectors) }
                survivor.speakingTime = totalTime

                if let forcedName {
                    survivor.displayName = forcedName
                    survivor.isNamed = true
                } else if let heir = Self.identityHeir(survivor: survivor, absorbed: absorbed) {
                    survivor.displayName = heir.displayName
                    survivor.isNamed = true
                    survivor.personId = heir.personId
                }
                if survivor.personId == nil {
                    survivor.personId = Self.inheritedPerson(survivor: survivor, absorbed: absorbed)
                }
                try survivor.update(db)
                try Speaker.filter(absorbedIds.contains(Column("id"))).deleteAll(db)
                try Self.recordEdit(db, recordingId: survivor.recordingId, kind: .speakerMerge, into: &keys)
            }
        }
    }

    /// Locuteur à garder quand on en fusionne plusieurs.
    ///
    /// Celui qui porte une identité (une fiche, sinon un nom choisi) ; à défaut, celui qui parle
    /// le plus. Rend nil quand plusieurs identités distinctes s'opposent : l'interface doit
    /// alors demander lequel garder plutôt que d'en effacer une en silence.
    public static func preferredSurvivor(among speakers: [Speaker]) -> Int64? {
        let identified = speakers.filter { $0.isNamed || $0.personId != nil }
        if identities(of: identified).count > 1 { return nil }
        if let carrier = identified.max(by: { lhs, rhs in
            (lhs.personId != nil ? 1 : 0, lhs.speakingTime) < (rhs.personId != nil ? 1 : 0, rhs.speakingTime)
        }) {
            return carrier.id
        }
        return speakers.max { $0.speakingTime < $1.speakingTime }?.id
    }

    /// Identité qu'un survivant anonyme reprend d'un absorbé, quand une seule se présente.
    private static func identityHeir(survivor: Speaker, absorbed: [Speaker]) -> Speaker? {
        guard !survivor.isNamed, survivor.personId == nil else { return nil }
        let identified = absorbed.filter { $0.isNamed || $0.personId != nil }
        guard identities(of: identified).count == 1 else { return nil }
        return identified.first { $0.personId != nil } ?? identified.first
    }

    /// Identités distinctes portées par des locuteurs : le nom affiché, sans casse. Un locuteur
    /// rattaché à la fiche de Marie et un autre seulement nommé Marie sont la même personne.
    private static func identities(of speakers: [Speaker]) -> Set<String> {
        Set(speakers.map { $0.displayName.trimmingCharacters(in: .whitespaces).lowercased() })
    }

    /// Fiche qu'un survivant nommé reprend d'un absorbé qui porte le même nom.
    private static func inheritedPerson(survivor: Speaker, absorbed: [Speaker]) -> Int64? {
        let candidates = Set(
            absorbed.filter { $0.personId != nil && $0.displayName == survivor.displayName }
                .compactMap(\.personId))
        return candidates.count == 1 ? candidates.first : nil
    }

    // MARK: - DIA-07 · Scission d'un locuteur en deux

    /// Part du temps de parole au-delà de laquelle l'empreinte d'un locuteur scindé ne le
    /// représente plus.
    ///
    /// L'empreinte est la moyenne de tous ses tours : quand une bonne part d'entre eux part
    /// vers un autre locuteur, elle mêle deux voix. L'enrôler enverrait cette voix mêlée dans
    /// la bibliothèque, qui reconnaîtrait ensuite l'une pour l'autre ; celle qu'un enrôlement
    /// antérieur y a déjà déposée part pour la même raison. Une petite part déplacée la laisse
    /// proche de la voix restante : la garder vaut mieux que perdre la reconnaissance.
    static let mixedVoicePrintShare = 0.25

    /// Détache les segments désignés vers un nouveau locuteur.
    @discardableResult
    public func split(
        speakerId: Int64, movingSegments segmentIds: [Int64], newName: String? = nil
    ) throws -> UndoToken {
        guard !segmentIds.isEmpty else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.noSegmentSelected", bundle: .module, value: "no segment selected",
                        comment: ""),
                    english: "no segment selected"))
        }
        let name = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try store.database.write { db in
            guard var source = try Speaker.fetchOne(db, key: speakerId) else {
                throw speakerNotFound(speakerId)
            }
            let segments = try fetchSegments(db, ids: segmentIds)
            guard segments.allSatisfy({ $0.recordingId == source.recordingId }) else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.speakerFromAnotherRecording", bundle: .module,
                            value: "the speaker belongs to another recording", comment: ""),
                        english: "the speaker belongs to another recording"))
            }
            let totalTime = try Double.fetchOne(
                db, sql: "SELECT COALESCE(SUM(\"end\" - start), 0) FROM segment WHERE speakerId = ?",
                arguments: [speakerId]) ?? 0
            let movedTime = segments.filter { $0.speakerId == speakerId }
                .reduce(0) { $0 + $1.duration }
            let mixesVoices =
                source.embedding != nil && totalTime > 0
                && movedTime / totalTime >= Self.mixedVoicePrintShare
            var keys = RowKeys(speakers: [speakerId], segments: Set(segmentIds))
            // La voix déposée dans la fiche fait partie de l'état d'avant : l'annulation de la
            // scission la rend à la fiche.
            if mixesVoices, let personId = source.personId {
                keys.voiceEmbeddings = try Self.contributedEmbeddings(
                    db, speaker: source, personId: personId)
            }
            return try Self.capture(db, keys: keys) { keys in
                let usedColors = try Speaker
                    .filter(Column("recordingId") == source.recordingId)
                    .fetchAll(db).map(\.colorIndex)
                let colorIndex = Self.nextColorIndex(used: usedColors)
                let named = name.flatMap { $0.isEmpty ? nil : $0 }
                var created = Speaker(
                    recordingId: source.recordingId,
                    engineLabel: "\(source.engineLabel)-split-\(Int(Date().timeIntervalSince1970))",
                    displayName: named ?? SpeakerNaming.defaultName(forColorIndex: colorIndex),
                    isNamed: named != nil,
                    colorIndex: colorIndex)
                try created.insert(db)
                guard let createdId = created.id else {
                    throw TranscriberError.invalidOperation(
                        detail(
                            localized: NSLocalizedString(
                                "error.speakerCreationFailed", bundle: .module,
                                value: "the speaker could not be created", comment: ""),
                            english: "the speaker could not be created"))
                }
                keys.speakers.insert(createdId)

                try db.execute(
                    sql: """
                        UPDATE segment SET speakerId = ?
                         WHERE id IN (\(segmentIds.map { _ in "?" }.joined(separator: ",")))
                        """,
                    arguments: StatementArguments([createdId] + segmentIds))

                if mixesVoices {
                    try VoiceEmbedding.deleteAll(db, keys: keys.voiceEmbeddings)
                    source.embedding = nil
                    try source.update(db)
                }
                try Self.refreshSpeakingTimes(db, recordingId: source.recordingId)
                try Self.recordEdit(db, recordingId: source.recordingId, kind: .speakerSplit, into: &keys)
            }
        }
    }

    // MARK: - DIA-08 · Réassignation de segments

    /// Attribue des segments à un locuteur, ou à personne.
    ///
    /// L'attribution devient celle que l'utilisateur a choisie : sa qualité passe à 1, et le
    /// passage cesse d'être signalé comme attribution incertaine.
    @discardableResult
    public func reassign(segmentIds: [Int64], to speakerId: Int64?) throws -> UndoToken {
        guard !segmentIds.isEmpty else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.noSegmentSelected", bundle: .module, value: "no segment selected",
                        comment: ""),
                    english: "no segment selected"))
        }
        return try store.database.write { db in
            let segments = try fetchSegments(db, ids: segmentIds)
            let recordingId = try singleRecording(of: segments)
            if let speakerId {
                guard let speaker = try Speaker.fetchOne(db, key: speakerId) else {
                    throw speakerNotFound(speakerId)
                }
                guard speaker.recordingId == recordingId else {
                    throw TranscriberError.invalidOperation(
                        detail(
                            localized: NSLocalizedString(
                                "error.speakerFromAnotherRecording", bundle: .module,
                                value: "the speaker belongs to another recording", comment: ""),
                            english: "the speaker belongs to another recording"))
                }
            }
            let changed = segments.filter { $0.speakerId != speakerId || $0.speakerQuality < 1 }
            guard !changed.isEmpty else { return UndoToken.empty }
            let ids = changed.compactMap(\.id)
            return try Self.capture(db, keys: RowKeys(segments: Set(ids))) { keys in
                let placeholders = ids.map { _ in "?" }.joined(separator: ",")
                let target: (any DatabaseValueConvertible)? = speakerId
                let arguments: [(any DatabaseValueConvertible)?] = [target] + ids.map { $0 }
                try db.execute(
                    sql: "UPDATE segment SET speakerId = ?, speakerQuality = 1 WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(arguments))
                try Self.refreshSpeakingTimes(db, recordingId: recordingId)
                try Self.recordEdit(db, recordingId: recordingId, kind: .reassignment, into: &keys)
            }
        }
    }

    // MARK: - DIA-09 · Scission d'un segment

    /// Coupe un segment en deux à l'instant donné, en répartissant les mots.
    @discardableResult
    public func splitSegment(segmentId: Int64, at time: Double) throws -> UndoToken {
        try store.database.write { db in
            guard let segment = try Segment.fetchOne(db, key: segmentId) else {
                throw segmentNotFound(segmentId)
            }
            guard time > segment.start, time < segment.end else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.splitPointOutsideSegment", bundle: .module,
                            value: "the split point is outside the segment", comment: ""),
                        english: "the split point is outside the segment"))
            }
            let words = try Word
                .filter(Column("segmentId") == segmentId)
                .order(Column("orderIndex")).fetchAll(db)

            let firstWords = words.filter { ($0.start + $0.end) / 2 < time }
            let secondWords = words.filter { ($0.start + $0.end) / 2 >= time }
            if !words.isEmpty {
                // Une moitié sans mot donnerait un segment au texte vide : mieux vaut
                // refuser que laisser l'utilisateur perdre du texte sans s'en apercevoir.
                guard !firstWords.isEmpty, !secondWords.isEmpty else {
                    throw TranscriberError.invalidOperation(
                        detail(
                            localized: NSLocalizedString(
                                "error.splitLeavesHalfEmpty", bundle: .module,
                                value: "the split point leaves one half without words",
                                comment: ""),
                            english: "the split point leaves one half without words"))
                }
            }

            let keys = RowKeys(segments: [segmentId], words: [segmentId])
            return try Self.capture(db, keys: keys) { keys in
                try Segment.deleteOne(db, key: segmentId)
                for (offset, group) in [firstWords, secondWords].enumerated() {
                    var new = segment
                    new.id = nil
                    new.start = offset == 0 ? segment.start : time
                    new.end = offset == 0 ? time : segment.end
                    // Sans mot horodaté (tour « [inaudible] », transcript sans horodatage mot
                    // à mot), il n'y a rien à répartir : les deux moitiés décrivent le même
                    // passage et gardent le texte d'origine, sinon la scission l'effacerait.
                    new.text = words.isEmpty
                        ? segment.text
                        : TranscriptMerger.joinWords(
                            group.map {
                                TranscribedWord(
                                    text: $0.text, start: $0.start, end: $0.end,
                                    confidence: $0.confidence)
                            })
                    new.orderIndex = segment.orderIndex * 2 + offset
                    try new.insert(db)
                    guard let newId = new.id else { continue }
                    keys.segments.insert(newId)
                    keys.words.insert(newId)
                    for (index, var word) in group.enumerated() {
                        word.id = nil
                        word.segmentId = newId
                        word.orderIndex = index
                        try word.insert(db)
                    }
                }
                try Self.renumber(db, recordingId: segment.recordingId)
                try Self.recordEdit(db, recordingId: segment.recordingId, kind: .segmentSplit, into: &keys)
            }
        }
    }

    /// Recolle des segments consécutifs d'un même locuteur en un seul (utile après une
    /// scission de trop).
    ///
    /// La sélection doit être d'un seul tenant et d'un seul locuteur : « Sélectionner tous ses
    /// segments » faisait apparaître le bouton, et un clic produisait un segment unique qui
    /// couvrait tout le fichier, avec le texte des autres locuteurs sous le nom du premier.
    @discardableResult
    public func mergeSegments(segmentIds: [Int64]) throws -> UndoToken {
        let unique = Array(Set(segmentIds))
        guard unique.count >= 2 else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.selectAtLeastTwoSegments", bundle: .module,
                        value: "select at least two segments", comment: ""),
                    english: "select at least two segments"))
        }
        return try store.database.write { db in
            let segments = try fetchSegments(db, ids: unique).sorted { $0.orderIndex < $1.orderIndex }
            let recordingId = try singleRecording(of: segments)
            guard let first = segments.first, let last = segments.last else {
                throw TranscriberError.notFound(
                    detail(
                        localized: NSLocalizedString(
                            "error.subject.segments", bundle: .module, value: "segments",
                            comment: ""),
                        english: "segments"))
            }
            let between = try Segment
                .filter(Column("recordingId") == recordingId)
                .filter(Column("orderIndex") >= first.orderIndex && Column("orderIndex") <= last.orderIndex)
                .fetchCount(db)
            guard between == segments.count else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.segmentsNotContiguous", bundle: .module,
                            value: "the segments are not consecutive", comment: ""),
                        english: "the segments are not consecutive"))
            }
            guard Set(segments.map(\.speakerId)).count == 1 else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.segmentsHaveSeveralSpeakers", bundle: .module,
                            value: "the segments belong to different speakers; reassign them first",
                            comment: ""),
                        english: "the segments belong to different speakers; reassign them first"))
            }

            let ids = Set(segments.compactMap(\.id))
            return try Self.capture(db, keys: RowKeys(segments: ids, words: ids)) { keys in
                var allWords: [Word] = []
                for segment in segments {
                    guard let id = segment.id else { continue }
                    allWords += try Word.filter(Column("segmentId") == id)
                        .order(Column("orderIndex")).fetchAll(db)
                }
                for id in ids { try Segment.deleteOne(db, key: id) }

                var merged = first
                merged.id = nil
                merged.end = segments.map(\.end).max() ?? last.end
                // Les textes se recollent tels qu'ils sont : un segment sans mot horodaté
                // (« [inaudible] ») ou corrigé à la main perdait sinon son texte, refait à
                // partir des seuls mots.
                merged.text = segments.map(\.text)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                merged.averageConfidence =
                    allWords.isEmpty
                    ? segments.map(\.averageConfidence).reduce(0, +) / Double(segments.count)
                    : allWords.map(\.confidence).reduce(0, +) / Double(allWords.count)
                merged.speakerQuality = segments.map(\.speakerQuality).min() ?? 1
                merged.hasOverlap = segments.contains(where: \.hasOverlap)
                merged.isInaudible = segments.allSatisfy(\.isInaudible)
                merged.isReviewed = segments.allSatisfy(\.isReviewed)
                try merged.insert(db)
                guard let mergedId = merged.id else {
                    throw TranscriberError.invalidOperation(
                        detail(
                            localized: NSLocalizedString(
                                "error.segmentMergeFailed", bundle: .module,
                                value: "the segments could not be merged", comment: ""),
                            english: "the segments could not be merged"))
                }
                keys.segments.insert(mergedId)
                keys.words.insert(mergedId)
                for (index, var word) in allWords.enumerated() {
                    word.id = nil
                    word.segmentId = mergedId
                    word.orderIndex = index
                    try word.insert(db)
                }
                try Self.renumber(db, recordingId: recordingId)
                try Self.recordEdit(db, recordingId: recordingId, kind: .segmentMerge, into: &keys)
            }
        }
    }

    // MARK: - EDI-01 · Édition du texte sans casser les horodatages

    /// Remplace le texte d'un segment et recale ses mots sur les horodatages existants.
    ///
    /// Le passage compte ensuite comme relu : l'utilisateur vient de le lire en entier pour le
    /// corriger, et il quitte la file de relecture.
    @discardableResult
    public func updateText(segmentId: Int64, text: String) throws -> UndoToken {
        try updateTexts([segmentId: text])
    }

    /// Remplace le texte de plusieurs segments en une seule transaction, annulable d'un coup.
    ///
    /// Un remplacement global passait segment par segment, sans rien inscrire dans
    /// l'historique : une fois sa feuille fermée, rien ne le défaisait.
    @discardableResult
    public func updateTexts(_ texts: [Int64: String]) throws -> UndoToken {
        guard !texts.isEmpty else { return UndoToken.empty }
        return try store.database.write { db in
            let segments = try fetchSegments(db, ids: Array(texts.keys))
            let changed = segments.filter { segment in
                guard let id = segment.id else { return false }
                return texts[id] != segment.text
            }
            guard !changed.isEmpty else { return UndoToken.empty }
            let ids = Set(changed.compactMap(\.id))
            return try Self.capture(db, keys: RowKeys(segments: ids, words: ids)) { keys in
                for var segment in changed {
                    guard let segmentId = segment.id, let text = texts[segmentId] else { continue }
                    let previousWords = try Word.filter(Column("segmentId") == segmentId)
                        .order(Column("orderIndex")).fetchAll(db)
                    try Word.filter(Column("segmentId") == segmentId).deleteAll(db)
                    // Un saut de ligne saisi à la main dans un segment sépare deux mots : le
                    // laisser dans un jeton le ferait entrer en base, puis polluer le rendu mot
                    // à mot, l'export JSON et l'index de recherche.
                    let tokens = text.split(whereSeparator: { $0 == " " || $0.isNewline })
                        .map(String.init)
                    let realigned = Self.realign(
                        tokens: tokens, previous: previousWords, start: segment.start,
                        end: segment.end)
                    for (index, word) in realigned.enumerated() {
                        var value = Word(
                            segmentId: segmentId, start: word.start, end: word.end, text: word.text,
                            confidence: word.confidence, orderIndex: index)
                        try value.insert(db)
                    }
                    segment.text = text
                    segment.isReviewed = true
                    if !realigned.isEmpty {
                        segment.averageConfidence =
                            realigned.map(\.confidence).reduce(0, +) / Double(realigned.count)
                    }
                    try segment.update(db)
                }
                for recordingId in Set(changed.map(\.recordingId)).sorted() {
                    try Self.recordEdit(db, recordingId: recordingId, kind: .text, into: &keys)
                }
            }
        }
    }

    /// Recale les mots saisis sur les horodatages existants.
    ///
    /// L'ordre saisi fait foi : les mots ne sont jamais triés. Les jetons sont appariés aux
    /// mots d'origine par plus longue sous-séquence commune, sans tenir compte de la casse, des
    /// accents ni de la ponctuation. Un mot apparié garde son instant ; une suite de mots
    /// nouveaux se partage l'intervalle laissé entre ses deux voisins appariés, qui est
    /// exactement celui des mots qu'elle remplace.
    ///
    /// L'ancien calage gardait l'instant d'un mot identique à la même position, sinon celui de
    /// la première occurrence du même mot, sinon une position proportionnelle à son rang, puis
    /// triait le tout par début : un mot ajouté en tête prenait l'instant du premier mot, et
    /// « donc le chat a vu le chien » s'affichait « donc chat le a vu chien le », à l'écran
    /// comme dans les sous-titres.
    static func realign(
        tokens: [String], previous: [Word], start: Double, end: Double
    ) -> [TranscribedWord] {
        guard !tokens.isEmpty else { return [] }
        let oldKeys = previous.map { matchKey($0.text) }
        let newKeys = tokens.map(matchKey)

        // La différence de Myers donne un script d'édition minimal : ce qu'elle garde des deux
        // côtés est une plus longue sous-séquence commune, dans l'ordre.
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in newKeys.difference(from: oldKeys) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let keptOld = oldKeys.indices.filter { !removed.contains($0) }
        let keptNew = newKeys.indices.filter { !inserted.contains($0) }
        var match = [Int?](repeating: nil, count: tokens.count)
        for (old, new) in zip(keptOld, keptNew) { match[new] = old }

        var result: [TranscribedWord] = []
        result.reserveCapacity(tokens.count)
        var index = 0
        while index < tokens.count {
            if let old = match[index] {
                let word = previous[old]
                result.append(
                    TranscribedWord(
                        text: tokens[index], start: word.start, end: word.end,
                        confidence: word.confidence))
                index += 1
                continue
            }
            var runEnd = index
            while runEnd < tokens.count, match[runEnd] == nil { runEnd += 1 }
            let lower = max(result.last?.end ?? start, start)
            let next = runEnd < tokens.count ? match[runEnd].map { previous[$0].start } : nil
            let upper = max(next ?? end, lower)
            let step = (upper - lower) / Double(runEnd - index)
            for (offset, position) in (index..<runEnd).enumerated() {
                result.append(
                    TranscribedWord(
                        text: tokens[position], start: lower + step * Double(offset),
                        end: lower + step * Double(offset + 1), confidence: 1))
            }
            index = runEnd
        }
        return result
    }

    /// Forme d'un mot pour l'appariement : sans casse, sans accents, sans ponctuation. Un
    /// jeton fait seulement de ponctuation garde sa forme, pour s'apparier à lui-même.
    private static func matchKey(_ token: String) -> String {
        let folded = token.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let stripped = String(
            String.UnicodeScalarView(
                folded.unicodeScalars.filter {
                    !CharacterSet.punctuationCharacters.contains($0)
                        && !CharacterSet.symbols.contains($0)
                }))
        return stripped.isEmpty ? folded : stripped
    }

    // MARK: - EDI-10 · Passages relus

    /// Marque des passages comme relus, ou les rend à la file de relecture.
    @discardableResult
    public func markReviewed(segmentIds: [Int64], reviewed: Bool = true) throws -> UndoToken {
        guard !segmentIds.isEmpty else { return UndoToken.empty }
        return try store.database.write { db in
            let segments = try fetchSegments(db, ids: segmentIds)
            let recordingId = try singleRecording(of: segments)
            let changed = segments.filter { $0.isReviewed != reviewed }.compactMap(\.id)
            guard !changed.isEmpty else { return UndoToken.empty }
            return try Self.capture(db, keys: RowKeys(segments: Set(changed))) { keys in
                let placeholders = changed.map { _ in "?" }.joined(separator: ",")
                let arguments: [any DatabaseValueConvertible] = [reviewed] + changed.map { $0 }
                try db.execute(
                    sql: "UPDATE segment SET isReviewed = ? WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(arguments))
                try Self.recordEdit(db, recordingId: recordingId, kind: .review, into: &keys)
            }
        }
    }

    // MARK: - Annulation et rétablissement

    /// Rétablit l'état d'avant l'opération et rend le jeton qui la refait.
    ///
    /// Le jeton rendu s'annule à son tour : l'inscrire dans le gestionnaire d'annulation au
    /// moment où l'on annule donne le rétablissement.
    @discardableResult
    public func revert(_ token: UndoToken) throws -> UndoToken {
        guard !token.isEmpty else { return token }
        return try store.database.write { db in
            try Self.restore(token.before, replacing: token.after, db, stale: staleUndo)
        }
    }

    /// Remet `target` en place de `current`, après avoir vérifié que `current` est bien l'état
    /// présent, et rend le jeton qui fait le chemin inverse.
    static func restore(
        _ target: RowSet, replacing current: RowSet, _ db: Database,
        stale: () -> TranscriberError
    ) throws -> UndoToken {
        let currentKeys = current.keys
        let present = try currentKeys.read(db)
        guard present.keys.containsRows(of: currentKeys) else { throw stale() }

        let targetKeys = target.keys
        let existing = try targetKeys.read(db)
        let existingPersons = existing.persons.byID
        let existingSpeakers = existing.speakers.byID
        let existingSegments = existing.segments.byID
        let existingEmbeddings = existing.voiceEmbeddings.byID
        let existingAnnotations = existing.annotations.byID
        let existingEdits = existing.edits.byID

        for var person in target.persons {
            if let old = person.id.flatMap({ existingPersons[$0] }) {
                try person.updateChanges(db, from: old)
            } else {
                try person.insert(db)
            }
        }
        for var speaker in target.speakers {
            // Une fiche supprimée depuis ne peut pas être rattachée de nouveau : le locuteur
            // revient, sans le lien.
            if let personId = speaker.personId, try !Person.exists(db, key: personId) {
                speaker.personId = nil
            }
            if let old = speaker.id.flatMap({ existingSpeakers[$0] }) {
                try speaker.updateChanges(db, from: old)
            } else {
                try speaker.insert(db)
            }
        }
        for var segment in target.segments {
            if let speakerId = segment.speakerId, try !Speaker.exists(db, key: speakerId) {
                segment.speakerId = nil
            }
            if let old = segment.id.flatMap({ existingSegments[$0] }) {
                try segment.updateChanges(db, from: old)
            } else {
                try segment.insert(db)
            }
        }
        for (segmentId, words) in target.words {
            try Word.filter(Column("segmentId") == segmentId).deleteAll(db)
            for var word in words { try word.insert(db) }
        }
        for var embedding in target.voiceEmbeddings {
            guard try Person.exists(db, key: embedding.personId) else { continue }
            if let old = embedding.id.flatMap({ existingEmbeddings[$0] }) {
                try embedding.updateChanges(db, from: old)
            } else {
                try embedding.insert(db)
            }
        }
        for var annotation in target.annotations {
            if let old = annotation.id.flatMap({ existingAnnotations[$0] }) {
                try annotation.updateChanges(db, from: old)
            } else {
                try annotation.insert(db)
            }
        }
        for var edit in target.edits {
            if let old = edit.id.flatMap({ existingEdits[$0] }) {
                try edit.updateChanges(db, from: old)
            } else {
                try edit.insert(db)
            }
        }

        // Ce que l'état présent porte et que l'état visé ne connaît pas a été créé par
        // l'opération : il disparaît. Les mots d'un segment supprimé partent en cascade.
        try ManualEdit.deleteAll(db, keys: currentKeys.edits.subtracting(targetKeys.edits))
        try Annotation.deleteAll(db, keys: currentKeys.annotations.subtracting(targetKeys.annotations))
        try VoiceEmbedding.deleteAll(
            db, keys: currentKeys.voiceEmbeddings.subtracting(targetKeys.voiceEmbeddings))
        try Segment.deleteAll(db, keys: currentKeys.segments.subtracting(targetKeys.segments))
        try Speaker.deleteAll(db, keys: currentKeys.speakers.subtracting(targetKeys.speakers))
        try Person.deleteAll(db, keys: currentKeys.persons.subtracting(targetKeys.persons))

        let touched = Set(
            (target.segments + present.segments).map(\.recordingId)
                + (target.speakers + present.speakers).map(\.recordingId))
        for recordingId in touched.sorted() {
            try renumber(db, recordingId: recordingId)
            try refreshSpeakingTimes(db, recordingId: recordingId)
        }
        return UndoToken(before: present, after: try targetKeys.read(db))
    }

    // MARK: - Utilitaires

    /// Lit l'état des lignes désignées, applique l'opération, relit les mêmes lignes et les
    /// lignes créées : le jeton qui en résulte défait exactement ce qui a été fait.
    static func capture(
        _ db: Database, keys: RowKeys, perform: (inout RowKeys) throws -> Void
    ) throws -> UndoToken {
        let before = try keys.read(db)
        var keys = keys
        try perform(&keys)
        return UndoToken(before: before, after: try keys.read(db))
    }

    /// Inscrit une correction manuelle au registre ; la ligne fait partie de l'état d'après,
    /// si bien que l'annulation la retire et que le rétablissement la remet.
    static func recordEdit(
        _ db: Database, recordingId: Int64, kind: ManualEdit.Kind, into keys: inout RowKeys
    ) throws {
        var edit = ManualEdit(recordingId: recordingId, kind: kind)
        try edit.insert(db)
        if let id = edit.id { keys.edits.insert(id) }
    }

    /// Segments désignés, tous présents : un identifiant inconnu fait échouer l'opération
    /// entière plutôt que de la réduire en silence aux autres.
    func fetchSegments(_ db: Database, ids: [Int64]) throws -> [Segment] {
        let segments = try Segment.fetchAll(db, keys: Set(ids))
        if let missing = Set(ids).subtracting(segments.compactMap(\.id)).min() {
            throw segmentNotFound(missing)
        }
        return segments
    }

    func singleRecording(of segments: [Segment]) throws -> Int64 {
        let recordings = Set(segments.map(\.recordingId))
        guard recordings.count == 1, let recordingId = recordings.first else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.segmentsFromSeveralRecordings", bundle: .module,
                        value: "the segments belong to different recordings", comment: ""),
                    english: "the segments belong to different recordings"))
        }
        return recordingId
    }

    static func refreshSpeakingTimes(_ db: Database, recordingId: Int64) throws {
        try db.execute(
            sql: """
                UPDATE speaker
                   SET speakingTime = COALESCE(
                       (SELECT SUM(segment.end - segment.start) FROM segment
                         WHERE segment.speakerId = speaker.id), 0)
                 WHERE speaker.recordingId = ?
                """,
            arguments: [recordingId])
    }

    /// Rend à chaque segment son rang dans l'ordre du temps, en une seule requête.
    ///
    /// Une écriture par segment renumérotait tous ceux qui suivent une scission, chacun
    /// réécrit dans l'index plein texte par déclencheur : 70 à 150 ms par scission sur une
    /// réunion de trois à six heures.
    static func renumber(_ db: Database, recordingId: Int64) throws {
        try db.execute(
            sql: """
                UPDATE segment
                   SET orderIndex = ranked.position
                  FROM (SELECT id, ROW_NUMBER() OVER (ORDER BY start, id) - 1 AS position
                          FROM segment WHERE recordingId = ?) AS ranked
                 WHERE segment.id = ranked.id AND segment.orderIndex != ranked.position
                """,
            arguments: [recordingId])
    }

    static func nextColorIndex(used: [Int]) -> Int {
        var index = 0
        let set = Set(used)
        while set.contains(index) { index += 1 }
        return index
    }
}

// MARK: - État des lignes

/// Identifiants des lignes touchées par une opération, table par table.
struct RowKeys: Sendable, Hashable {
    var persons: Set<Int64> = []
    var speakers: Set<Int64> = []
    var segments: Set<Int64> = []
    /// Segments dont la liste de mots fait partie de l'état.
    var words: Set<Int64> = []
    var voiceEmbeddings: Set<Int64> = []
    var annotations: Set<Int64> = []
    var edits: Set<Int64> = []

    /// Vrai si toutes les lignes de `other` figurent ici (les mots exceptés, qui suivent leur
    /// segment).
    func containsRows(of other: RowKeys) -> Bool {
        other.persons.isSubset(of: persons) && other.speakers.isSubset(of: speakers)
            && other.segments.isSubset(of: segments)
            && other.voiceEmbeddings.isSubset(of: voiceEmbeddings)
            && other.annotations.isSubset(of: annotations) && other.edits.isSubset(of: edits)
    }

    /// Lit les lignes désignées qui existent encore.
    func read(_ db: Database) throws -> RowSet {
        var set = RowSet()
        if !persons.isEmpty { set.persons = try Person.fetchAll(db, keys: persons) }
        if !speakers.isEmpty { set.speakers = try Speaker.fetchAll(db, keys: speakers) }
        if !segments.isEmpty { set.segments = try Segment.fetchAll(db, keys: segments) }
        let withWords = Set(set.segments.compactMap(\.id)).intersection(words)
        if !withWords.isEmpty {
            let rows = try Word
                .filter(withWords.contains(Column("segmentId")))
                .order(Column("segmentId"), Column("orderIndex"))
                .fetchAll(db)
            var grouped = Dictionary(grouping: rows, by: \.segmentId)
            for id in withWords where grouped[id] == nil { grouped[id] = [] }
            set.words = grouped
        }
        if !voiceEmbeddings.isEmpty {
            set.voiceEmbeddings = try VoiceEmbedding.fetchAll(db, keys: voiceEmbeddings)
        }
        if !annotations.isEmpty { set.annotations = try Annotation.fetchAll(db, keys: annotations) }
        if !edits.isEmpty { set.edits = try ManualEdit.fetchAll(db, keys: edits) }
        return set
    }
}

/// Lignes touchées par une opération, dans l'état où elles étaient à un instant donné.
struct RowSet: Sendable {
    var persons: [Person] = []
    var speakers: [Speaker] = []
    var segments: [Segment] = []
    /// Mots des segments dont la liste fait partie de l'état. Une clé absente laisse les mots
    /// du segment tels qu'ils sont.
    var words: [Int64: [Word]] = [:]
    var voiceEmbeddings: [VoiceEmbedding] = []
    var annotations: [Annotation] = []
    var edits: [ManualEdit] = []

    var isEmpty: Bool {
        persons.isEmpty && speakers.isEmpty && segments.isEmpty && words.isEmpty
            && voiceEmbeddings.isEmpty && annotations.isEmpty && edits.isEmpty
    }

    var keys: RowKeys {
        RowKeys(
            persons: Set(persons.compactMap(\.id)), speakers: Set(speakers.compactMap(\.id)),
            segments: Set(segments.compactMap(\.id)), words: Set(words.keys),
            voiceEmbeddings: Set(voiceEmbeddings.compactMap(\.id)),
            annotations: Set(annotations.compactMap(\.id)), edits: Set(edits.compactMap(\.id)))
    }

    var recordingIds: Set<Int64> {
        Set(
            speakers.map(\.recordingId) + segments.map(\.recordingId)
                + annotations.map(\.recordingId) + edits.map(\.recordingId))
    }
}

extension Array where Element: Identifiable, Element.ID == Int64? {
    /// Éléments indexés par identifiant, ceux qui n'en ont pas étant ignorés.
    fileprivate var byID: [Int64: Element] {
        var result: [Int64: Element] = [:]
        for element in self {
            if let id = element.id { result[id] = element }
        }
        return result
    }
}
