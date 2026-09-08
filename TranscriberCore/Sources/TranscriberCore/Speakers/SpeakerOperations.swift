import Foundation
import GRDB

/// Correction manuelle de la diarisation. C'est la partie du produit que l'utilisateur
/// touche le plus : chaque opération est atomique, instantanée et annulable (EDI-11).
public struct SpeakerOperations: Sendable {

    /// Données nécessaires pour défaire une opération.
    public enum UndoToken: Sendable {
        case rename(
            speakerId: Int64, previousName: String, previousPersonId: Int64?, wasNamed: Bool)
        case restoreSpeakers(
            speakers: [Speaker], segmentAssignments: [Int64: Int64?], survivorSpeakerId: Int64,
            survivorPreviousName: String, survivorPreviousEmbedding: Data?,
            survivorPreviousIsNamed: Bool)
        case reassign(assignments: [Int64: Int64?], createdSpeakerId: Int64?)
        case splitSegment(
            originalSegment: Segment, originalWords: [Word], createdSegmentIds: [Int64])
        case mergeSegments(
            restoredSegments: [Segment], restoredWords: [Int64: [Word]], createdSegmentId: Int64)
        case editText(segmentId: Int64, previousText: String, previousWords: [Word])
        /// Plusieurs renommages faits d'un coup, défaits d'un coup.
        case renameMany(previous: [Int64: RenamedSpeaker])
    }

    /// État d'un locuteur avant un renommage groupé.
    public struct RenamedSpeaker: Sendable, Hashable {
        public var name: String
        public var isNamed: Bool

        public init(name: String, isNamed: Bool) {
            self.name = name
            self.isNamed = isNamed
        }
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
    private func detail(
        localized: @autoclosure () -> String, english: @autoclosure () -> String
    ) -> String {
        switch errorAudience {
        case .interface: return localized()
        case .machine: return english()
        }
    }

    // MARK: - DIA-05 · Renommage global

    @discardableResult
    public func rename(speakerId: Int64, to name: String, personId: Int64? = nil) throws -> UndoToken
    {
        try store.database.write { db in
            guard var speaker = try Speaker.fetchOne(db, key: speakerId) else {
                throw TranscriberError.notFound(
                    detail(
                        localized: String(
                            format: NSLocalizedString(
                                "error.subject.speaker", bundle: .module, value: "speaker %lld",
                                comment: ""), speakerId),
                        english: "speaker \(speakerId)"))
            }
            let token = UndoToken.rename(
                speakerId: speakerId, previousName: speaker.displayName,
                previousPersonId: speaker.personId, wasNamed: speaker.isNamed)
            speaker.displayName = name
            speaker.isNamed = true
            if let personId { speaker.personId = personId }
            try speaker.update(db)
            return token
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
            var previous: [Int64: RenamedSpeaker] = [:]
            for (speakerId, name) in names {
                guard var speaker = try Speaker.fetchOne(db, key: speakerId) else { continue }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                previous[speakerId] = RenamedSpeaker(
                    name: speaker.displayName, isNamed: speaker.isNamed)
                speaker.displayName = trimmed
                speaker.isNamed = true
                try speaker.update(db)
            }
            return UndoToken.renameMany(previous: previous)
        }
    }

    // MARK: - DIA-06 · Fusion de deux locuteurs détectés à tort comme distincts

    @discardableResult
    public func merge(speakerIds: [Int64], into survivorId: Int64, name: String? = nil) throws
        -> UndoToken
    {
        let absorbed = speakerIds.filter { $0 != survivorId }
        guard !absorbed.isEmpty else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.noSpeakerToMerge", bundle: .module, value: "no speaker to merge",
                        comment: ""),
                    english: "no speaker to merge"))
        }

        return try store.database.write { db in
            guard var survivor = try Speaker.fetchOne(db, key: survivorId) else {
                throw TranscriberError.notFound(
                    detail(
                        localized: String(
                            format: NSLocalizedString(
                                "error.subject.speaker", bundle: .module, value: "speaker %lld",
                                comment: ""), survivorId),
                        english: "speaker \(survivorId)"))
            }
            let removed = try Speaker.filter(absorbed.contains(Column("id"))).fetchAll(db)
            let affected = try Segment.filter(absorbed.contains(Column("speakerId"))).fetchAll(db)

            var previousAssignments: [Int64: Int64?] = [:]
            for segment in affected {
                if let id = segment.id { previousAssignments[id] = segment.speakerId }
            }

            let survivorPreviousName = survivor.displayName
            // Capturées avant la moyenne des empreintes et le renommage : sans elles,
            // l'annulation laisserait au survivant une voix composite, qui partirait dans
            // la bibliothèque au premier enrôlement (VOX-04).
            let survivorPreviousEmbedding = survivor.embedding
            let survivorPreviousIsNamed = survivor.isNamed

            try db.execute(
                sql: """
                    UPDATE segment SET speakerId = ?
                     WHERE speakerId IN (\(absorbed.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments([survivorId] + absorbed))

            // L'empreinte du survivant devient la moyenne pondérée des empreintes fusionnées.
            var vectors: [[Float]] = []
            var totalTime = survivor.speakingTime
            if let vector = survivor.embeddingVector { vectors.append(vector) }
            for speaker in removed {
                if let vector = speaker.embeddingVector { vectors.append(vector) }
                totalTime += speaker.speakingTime
            }
            if !vectors.isEmpty { survivor.embeddingVector = VectorCodec.mean(vectors) }
            survivor.speakingTime = totalTime
            if let name {
                survivor.displayName = name
                survivor.isNamed = true
            }
            try survivor.update(db)

            try Speaker.filter(absorbed.contains(Column("id"))).deleteAll(db)

            return UndoToken.restoreSpeakers(
                speakers: removed,
                segmentAssignments: previousAssignments,
                survivorSpeakerId: survivorId,
                survivorPreviousName: survivorPreviousName,
                survivorPreviousEmbedding: survivorPreviousEmbedding,
                survivorPreviousIsNamed: survivorPreviousIsNamed)
        }
    }

    // MARK: - DIA-07 · Scission d'un locuteur en deux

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
        return try store.database.write { db in
            guard let source = try Speaker.fetchOne(db, key: speakerId) else {
                throw TranscriberError.notFound(
                    detail(
                        localized: String(
                            format: NSLocalizedString(
                                "error.subject.speaker", bundle: .module, value: "speaker %lld",
                                comment: ""), speakerId),
                        english: "speaker \(speakerId)"))
            }
            let usedColors = try Speaker
                .filter(Column("recordingId") == source.recordingId)
                .fetchAll(db).map(\.colorIndex)
            let colorIndex = Self.nextColorIndex(used: usedColors)
            var created = Speaker(
                recordingId: source.recordingId,
                engineLabel: "\(source.engineLabel)-split-\(Int(Date().timeIntervalSince1970))",
                displayName: newName ?? SpeakerNaming.defaultName(forColorIndex: colorIndex),
                isNamed: newName != nil,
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

            var previous: [Int64: Int64?] = [:]
            for id in segmentIds {
                if let segment = try Segment.fetchOne(db, key: id) {
                    previous[id] = segment.speakerId
                }
            }
            try db.execute(
                sql: """
                    UPDATE segment SET speakerId = ?
                     WHERE id IN (\(segmentIds.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments([createdId] + segmentIds))

            try Self.refreshSpeakingTimes(db, recordingId: source.recordingId)
            return UndoToken.reassign(assignments: previous, createdSpeakerId: createdId)
        }
    }

    // MARK: - DIA-08 · Réassignation de segments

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
            var previous: [Int64: Int64?] = [:]
            var recordingId: Int64?
            for id in segmentIds {
                if let segment = try Segment.fetchOne(db, key: id) {
                    previous[id] = segment.speakerId
                    recordingId = segment.recordingId
                }
            }
            let placeholders = segmentIds.map { _ in "?" }.joined(separator: ",")
            if let speakerId {
                try db.execute(
                    sql: "UPDATE segment SET speakerId = ? WHERE id IN (\(placeholders))",
                    arguments: StatementArguments([speakerId] + segmentIds))
            } else {
                try db.execute(
                    sql: "UPDATE segment SET speakerId = NULL WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(segmentIds))
            }
            if let recordingId { try Self.refreshSpeakingTimes(db, recordingId: recordingId) }
            return UndoToken.reassign(assignments: previous, createdSpeakerId: nil)
        }
    }

    // MARK: - DIA-09 · Scission d'un segment

    /// Coupe un segment en deux à l'instant donné, en répartissant les mots.
    @discardableResult
    public func splitSegment(segmentId: Int64, at time: Double) throws -> UndoToken {
        try store.database.write { db in
            guard let segment = try Segment.fetchOne(db, key: segmentId) else {
                throw TranscriberError.notFound(
                    detail(
                        localized: String(
                            format: NSLocalizedString(
                                "error.subject.segment", bundle: .module, value: "segment %lld",
                                comment: ""), segmentId),
                        english: "segment \(segmentId)"))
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

            try Segment.deleteOne(db, key: segmentId)

            var created: [Int64] = []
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
                created.append(newId)
                for (index, var word) in group.enumerated() {
                    word.id = nil
                    word.segmentId = newId
                    word.orderIndex = index
                    try word.insert(db)
                }
            }
            try Self.renumber(db, recordingId: segment.recordingId)
            return UndoToken.splitSegment(
                originalSegment: segment, originalWords: words, createdSegmentIds: created)
        }
    }

    /// Recolle des segments consécutifs en un seul (utile après une scission de trop).
    @discardableResult
    public func mergeSegments(segmentIds: [Int64]) throws -> UndoToken {
        guard segmentIds.count >= 2 else {
            throw TranscriberError.invalidOperation(
                detail(
                    localized: NSLocalizedString(
                        "error.selectAtLeastTwoSegments", bundle: .module,
                        value: "select at least two segments", comment: ""),
                    english: "select at least two segments"))
        }
        return try store.database.write { db in
            let segments = try Segment
                .filter(segmentIds.contains(Column("id")))
                .order(Column("orderIndex")).fetchAll(db)
            guard let first = segments.first, let last = segments.last else {
                throw TranscriberError.notFound(
                    detail(
                        localized: NSLocalizedString(
                            "error.subject.segments", bundle: .module, value: "segments",
                            comment: ""),
                        english: "segments"))
            }
            var restoredWords: [Int64: [Word]] = [:]
            var allWords: [Word] = []
            for segment in segments {
                guard let id = segment.id else { continue }
                let words = try Word.filter(Column("segmentId") == id)
                    .order(Column("orderIndex")).fetchAll(db)
                restoredWords[id] = words
                allWords.append(contentsOf: words)
            }
            for segment in segments { if let id = segment.id { try Segment.deleteOne(db, key: id) } }

            var merged = first
            merged.id = nil
            merged.end = last.end
            merged.text = TranscriptMerger.joinWords(
                allWords.map {
                    TranscribedWord(
                        text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
                })
            try merged.insert(db)
            guard let mergedId = merged.id else {
                throw TranscriberError.invalidOperation(
                    detail(
                        localized: NSLocalizedString(
                            "error.segmentMergeFailed", bundle: .module,
                            value: "the segments could not be merged", comment: ""),
                        english: "the segments could not be merged"))
            }
            for (index, var word) in allWords.enumerated() {
                word.id = nil
                word.segmentId = mergedId
                word.orderIndex = index
                try word.insert(db)
            }
            try Self.renumber(db, recordingId: first.recordingId)
            return UndoToken.mergeSegments(
                restoredSegments: segments, restoredWords: restoredWords,
                createdSegmentId: mergedId)
        }
    }

    // MARK: - EDI-01 · Édition du texte sans casser les horodatages

    @discardableResult
    public func updateText(segmentId: Int64, text: String) throws -> UndoToken {
        try store.database.write { db in
            guard var segment = try Segment.fetchOne(db, key: segmentId) else {
                throw TranscriberError.notFound(
                    detail(
                        localized: String(
                            format: NSLocalizedString(
                                "error.subject.segment", bundle: .module, value: "segment %lld",
                                comment: ""), segmentId),
                        english: "segment \(segmentId)"))
            }
            let previousWords = try Word.filter(Column("segmentId") == segmentId)
                .order(Column("orderIndex")).fetchAll(db)
            let token = UndoToken.editText(
                segmentId: segmentId, previousText: segment.text, previousWords: previousWords)
            segment.text = text
            try segment.update(db)
            // Les mots sont réalignés proportionnellement sur la durée du segment : les
            // horodatages restent cohérents même après réécriture complète.
            try Word.filter(Column("segmentId") == segmentId).deleteAll(db)
            // Un saut de ligne saisi a la main dans un segment separe deux mots : le
            // laisser dans un jeton le ferait entrer en base, puis polluer le rendu mot a
            // mot, l'export JSON et l'index de recherche.
            let tokens = text.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
            if !tokens.isEmpty {
                let realigned = Self.realign(
                    tokens: tokens, previous: previousWords, start: segment.start, end: segment.end)
                for (index, word) in realigned.enumerated() {
                    var value = Word(
                        segmentId: segmentId, start: word.start, end: word.end, text: word.text,
                        confidence: word.confidence, orderIndex: index)
                    try value.insert(db)
                }
            }
            return token
        }
    }

    /// Conserve les horodatages des mots inchangés, interpole les autres.
    static func realign(
        tokens: [String], previous: [Word], start: Double, end: Double
    ) -> [TranscribedWord] {
        guard !tokens.isEmpty else { return [] }
        let duration = max(0.001, end - start)
        var result: [TranscribedWord] = []
        result.reserveCapacity(tokens.count)

        // Alignement simple : les mots identiques à la même position gardent leur timing.
        for (index, token) in tokens.enumerated() {
            let normalized = token.lowercased()
            if index < previous.count, previous[index].text.lowercased() == normalized {
                let old = previous[index]
                result.append(
                    TranscribedWord(
                        text: token, start: old.start, end: old.end, confidence: old.confidence))
            } else if let match = previous.first(where: { $0.text.lowercased() == normalized }),
                !result.contains(where: { $0.start == match.start })
            {
                result.append(
                    TranscribedWord(
                        text: token, start: match.start, end: match.end,
                        confidence: match.confidence))
            } else {
                let ratio = Double(index) / Double(tokens.count)
                let nextRatio = Double(index + 1) / Double(tokens.count)
                result.append(
                    TranscribedWord(
                        text: token, start: start + duration * ratio,
                        end: start + duration * nextRatio, confidence: 1))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    // MARK: - Annulation

    public func revert(_ token: UndoToken) throws {
        try store.database.write { db in
            switch token {
            case .rename(let speakerId, let previousName, let previousPersonId, let wasNamed):
                if var speaker = try Speaker.fetchOne(db, key: speakerId) {
                    speaker.displayName = previousName
                    speaker.isNamed = wasNamed
                    speaker.personId = previousPersonId
                    try speaker.update(db)
                }

            case .renameMany(let previous):
                for (speakerId, state) in previous {
                    if var speaker = try Speaker.fetchOne(db, key: speakerId) {
                        speaker.displayName = state.name
                        speaker.isNamed = state.isNamed
                        try speaker.update(db)
                    }
                }

            case .restoreSpeakers(
                let speakers, let assignments, let survivorId, let survivorPreviousName,
                let survivorPreviousEmbedding, let survivorPreviousIsNamed):
                for var speaker in speakers {
                    try speaker.insert(db)
                }
                for (segmentId, speakerId) in assignments {
                    if var segment = try Segment.fetchOne(db, key: segmentId) {
                        segment.speakerId = speakerId
                        try segment.update(db)
                    }
                }
                if var survivor = try Speaker.fetchOne(db, key: survivorId) {
                    survivor.displayName = survivorPreviousName
                    survivor.isNamed = survivorPreviousIsNamed
                    survivor.embedding = survivorPreviousEmbedding
                    try survivor.update(db)
                    // Le temps de parole n'a pas à être mémorisé : il est recalculé ici
                    // depuis les segments qui viennent d'être rendus à leur locuteur.
                    try Self.refreshSpeakingTimes(db, recordingId: survivor.recordingId)
                }

            case .reassign(let assignments, let createdSpeakerId):
                var recordingId: Int64?
                for (segmentId, speakerId) in assignments {
                    if var segment = try Segment.fetchOne(db, key: segmentId) {
                        segment.speakerId = speakerId
                        try segment.update(db)
                        recordingId = segment.recordingId
                    }
                }
                if let createdSpeakerId { try Speaker.deleteOne(db, key: createdSpeakerId) }
                if let recordingId { try Self.refreshSpeakingTimes(db, recordingId: recordingId) }

            case .splitSegment(let originalSegment, let originalWords, let createdSegmentIds):
                for id in createdSegmentIds { try Segment.deleteOne(db, key: id) }
                // La table est en AUTOINCREMENT : SQLite ne réattribue jamais un
                // identifiant supprimé, on peut donc rendre au segment le sien. C'est
                // indispensable, car les jetons empilés plus tôt (édition de texte,
                // réassignation) désignent ce segment par son identifiant et ne feraient
                // rien en silence s'il changeait.
                var restored = originalSegment
                try restored.insert(db)
                for var word in originalWords { try word.insert(db) }
                try Self.renumber(db, recordingId: originalSegment.recordingId)

            case .mergeSegments(let restoredSegments, let restoredWords, let createdSegmentId):
                try Segment.deleteOne(db, key: createdSegmentId)
                for var segment in restoredSegments {
                    // Même raison que pour la scission : les identifiants d'origine sont
                    // libres et les jetons plus anciens s'appuient dessus.
                    try segment.insert(db)
                    guard let id = segment.id, let words = restoredWords[id] else { continue }
                    for var word in words { try word.insert(db) }
                }
                if let recordingId = restoredSegments.first?.recordingId {
                    try Self.renumber(db, recordingId: recordingId)
                }

            case .editText(let segmentId, let previousText, let previousWords):
                guard var segment = try Segment.fetchOne(db, key: segmentId) else {
                    throw TranscriberError.notFound(
                        detail(
                            localized: String(
                                format: NSLocalizedString(
                                    "error.subject.segment", bundle: .module, value: "segment %lld",
                                    comment: ""), segmentId),
                            english: "segment \(segmentId)"))
                }
                segment.text = previousText
                try segment.update(db)
                // Le texte seul ne suffit pas : updateText a détruit puis recréé les mots,
                // l'éditeur et les sous-titres lisent la table `word` alors que les exports
                // texte lisent `segment.text`. N'en remettre qu'un des deux les fait diverger.
                try Word.filter(Column("segmentId") == segmentId).deleteAll(db)
                for (index, var word) in previousWords.enumerated() {
                    word.id = nil
                    word.segmentId = segmentId
                    word.orderIndex = index
                    try word.insert(db)
                }
            }
        }
    }

    // MARK: - Utilitaires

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

    static func renumber(_ db: Database, recordingId: Int64) throws {
        let segments = try Segment
            .filter(Column("recordingId") == recordingId)
            .order(Column("start")).fetchAll(db)
        for (index, var segment) in segments.enumerated() where segment.orderIndex != index {
            segment.orderIndex = index
            try segment.update(db)
        }
    }

    static func nextColorIndex(used: [Int]) -> Int {
        var index = 0
        let set = Set(used)
        while set.contains(index) { index += 1 }
        return index
    }

}
