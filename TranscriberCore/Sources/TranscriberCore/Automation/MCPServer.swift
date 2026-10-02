import Foundation
import GRDB

/// Serveur MCP local (AUT-04) : expose la bibliothèque à un agent qui tourne sur la machine,
/// en JSON-RPC 2.0 sur l'entrée et la sortie standard.
///
/// Aucune socket réseau n'est ouverte : seul un processus lancé par l'utilisateur peut
/// dialoguer avec ce serveur.
public struct MCPServer: Sendable {

    public static let protocolVersion = "2024-11-05"

    /// Erreur du protocole lui-même, rendue comme erreur JSON-RPC. Une erreur d'un outil
    /// (enregistrement introuvable, identifiants incohérents) n'en est pas une : elle part
    /// dans le résultat, marquée `isError`, pour que l'agent la lise et se corrige au lieu
    /// de croire le serveur en panne.
    struct ProtocolError: Error {
        let code: Int
        let message: String

        static func methodNotFound(_ method: String) -> ProtocolError {
            ProtocolError(code: -32601, message: "Method not found: \(method)")
        }
        static func invalidParams(_ detail: String) -> ProtocolError {
            ProtocolError(code: -32602, message: "Invalid params: \(detail)")
        }
    }

    private let store: LibraryStore
    private let workspace: Workspace

    public init(store: LibraryStore, workspace: Workspace) {
        self.store = store
        self.workspace = workspace
    }

    /// Boucle de service : lit les messages ligne par ligne jusqu'à la fermeture de l'entrée.
    public func run() throws {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = respond(toLine: line) { emit(response) }
        }
    }

    /// Réponse à une ligne reçue, ou nil quand le message n'en attend pas (notification,
    /// réponse du client).
    func respond(toLine line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data)
        else {
            return errorResponse(id: nil, code: -32700, message: "Parse error: invalid JSON")
        }
        guard let request = parsed as? [String: Any] else {
            return errorResponse(
                id: nil, code: -32600, message: "Invalid Request: a JSON object is expected")
        }
        // Une notification n'a pas d'identifiant et n'attend aucune réponse, pas même une
        // erreur. La présence de la clé compte, pas sa valeur.
        let isNotification = !request.keys.contains("id")
        let id = request["id"]

        guard let method = request["method"] as? String else {
            // Réponse du client à une requête du serveur : rien à répondre.
            if request["result"] != nil || request["error"] != nil { return nil }
            // Sans méthode, une requête restait sans réponse : le client attendait jusqu'à
            // son délai sans savoir pourquoi.
            return isNotification
                ? nil
                : errorResponse(id: id, code: -32600, message: "Invalid Request: missing method")
        }
        let params = request["params"] as? [String: Any] ?? [:]

        do {
            let result = try handle(method: method, params: params)
            return isNotification ? nil : ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
        } catch let failure as ProtocolError {
            return isNotification
                ? nil : errorResponse(id: id, code: failure.code, message: failure.message)
        } catch let failure as TranscriberError {
            return isNotification
                ? nil : errorResponse(id: id, code: -32603, message: protocolMessage(for: failure))
        } catch {
            // Erreur interne : on rapporte la forme brute plutôt que
            // `localizedDescription`, qui suivrait la langue de l'interface.
            return isNotification
                ? nil : errorResponse(id: id, code: -32603, message: String(describing: error))
        }
    }

    // MARK: - Méthodes

    func handle(method: String, params: [String: Any]) throws -> Any {
        switch method {
        case "initialize":
            return [
                "protocolVersion": Self.protocolVersion,
                "capabilities": ["tools": [:] as [String: Any]],
                "serverInfo": ["name": "transcriber", "version": "1.0"],
            ]
        case "tools/list":
            return ["tools": Self.toolDefinitions]
        case "tools/call":
            guard let name = params["name"] as? String else {
                throw ProtocolError.invalidParams("the tool name is missing")
            }
            guard Self.toolNames.contains(name) else {
                throw ProtocolError.invalidParams("unknown tool: \(name)")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try call(tool: name, arguments: arguments)
                return ["content": [["type": "text", "text": text]], "isError": false]
            } catch let failure as TranscriberError {
                return [
                    "content": [["type": "text", "text": protocolMessage(for: failure)]],
                    "isError": true,
                ]
            }
        case "ping":
            return [:] as [String: Any]
        default:
            throw ProtocolError.methodNotFound(method)
        }
    }

    func call(tool: String, arguments: [String: Any]) throws -> String {
        switch tool {
        case "list_recordings":
            let recordings = try store.allRecordings()
            return try json(
                recordings.map {
                    [
                        "id": $0.id ?? 0, "title": $0.title, "duration": $0.duration,
                        "status": $0.status.rawValue, "language": $0.language ?? "",
                    ] as [String: Any]
                })

        case "get_transcript":
            let id = try int(arguments["recording_id"], name: "recording_id")
            let includeWords = try bool(arguments["include_words"], name: "include_words") ?? false
            let offset = try optionalInt(arguments["offset"], name: "offset", minimum: 0) ?? 0
            let limit = try optionalInt(arguments["limit"], name: "limit", minimum: 1)
            guard let document = try store.loadDocument(recordingId: id) else {
                throw TranscriberError.notFound("recording \(id)")
            }
            // Sans les mots horodatés par défaut : ils pesaient vingt fois le texte, et une
            // transcription de quelques minutes dépassait déjà ce qu'un client accepte d'un
            // outil. Une tranche de segments permet de lire un long document par morceaux.
            let total = document.segments.count
            let start = Int(min(offset, Int64(total)))
            // La limite est bornée avant l'addition : proche du plus grand entier, la somme
            // débordait et le piège arrêtait le serveur, session comprise.
            let end = start + Int(min(limit ?? Int64(total), Int64(total - start)))
            let data = try TranscriptExporter.renderJSON(
                document, includeWords: includeWords, segments: start..<end)
            var object = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            object["segment_count"] = total
            object["offset"] = start
            if end < total { object["next_offset"] = end }
            return try json(object)

        case "search":
            guard let query = arguments["query"] as? String else {
                throw TranscriberError.invalidOperation("string parameter expected: query")
            }
            // Une requête vide rendait une liste vide, indiscernable d'une recherche sans
            // résultat : l'agent concluait que la bibliothèque ne contenait rien.
            guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else {
                throw TranscriberError.invalidOperation(
                    "the query must contain at least 2 characters")
            }
            let limit = Int(try optionalInt(arguments["limit"], name: "limit", minimum: 1) ?? 40)
            let bounded = min(limit, 200)
            let segments = try store.search(query, limit: bounded).map {
                [
                    "kind": "segment", "recording_id": $0.recordingId,
                    "recording": $0.recordingTitle, "speaker": $0.speakerName ?? "",
                    "start": $0.start, "text": Self.plainSnippet($0.snippet),
                ] as [String: Any]
            }
            // Les notes sont annoncées cherchables : elles l'étaient dans l'application,
            // pas pour un agent, qui ne retrouvait pas une note qu'il venait d'écrire.
            let notes = try store.searchNotes(query, limit: bounded).map {
                [
                    "kind": "note", "recording_id": $0.recordingId,
                    "recording": $0.recordingTitle, "text": Self.plainSnippet($0.snippet),
                ] as [String: Any]
            }
            return try json(segments + notes)

        case "get_summary":
            let id = try int(arguments["recording_id"], name: "recording_id")
            guard try store.recording(id: id) != nil else {
                throw TranscriberError.notFound("recording \(id)")
            }
            let summary = try store.summary(recordingId: id)
            return try json([
                "recording_id": id, "summary": summary?.text ?? "",
                "edited": summary?.isEdited ?? false,
            ] as [String: Any])

        case "set_notes":
            let id = try int(arguments["recording_id"], name: "recording_id")
            guard let recording = try store.recording(id: id) else {
                throw TranscriberError.notFound("recording \(id)")
            }
            // Un argument absent n'est pas un effacement : sans cette garde, un appel
            // maladroit viderait des notes qu'aucune annulation ne rendrait.
            guard let notes = arguments["notes"] as? String else {
                throw TranscriberError.invalidOperation(
                    "set_notes requires a notes argument; pass an empty string to clear them")
            }
            // « Ajoute une note » ne doit pas effacer les précédentes : le mode ajout les
            // garde, et la réponse rend l'ancien texte pour qu'un remplacement se répare.
            let append = try bool(arguments["append"], name: "append") ?? false
            let previous = recording.notes ?? ""
            let updated: String
            if append {
                updated = [previous, notes].filter { !$0.isEmpty }.joined(separator: "\n\n")
            } else {
                updated = notes
            }
            try store.updateNotes(recordingId: id, notes: updated)
            return try json([
                "recording_id": id, "notes": updated, "previous_notes": previous,
            ] as [String: Any])

        case "list_speakers":
            let id = try int(arguments["recording_id"], name: "recording_id")
            // Un identifiant inconnu rendait une liste vide, comme un enregistrement sans
            // locuteur : l'agent ne pouvait pas distinguer l'erreur du résultat.
            guard try store.recording(id: id) != nil else {
                throw TranscriberError.notFound("recording \(id)")
            }
            let statistics = try store.statistics(recordingId: id)
            return try json(
                statistics.map {
                    [
                        "id": $0.speakerId, "name": $0.name, "speaking_time": $0.speakingTime,
                        "turns": $0.turnCount, "words": $0.wordCount,
                    ] as [String: Any]
                })

        case "rename_speaker":
            let speakerId = try int(arguments["speaker_id"], name: "speaker_id")
            guard let raw = arguments["name"] as? String else {
                throw TranscriberError.invalidOperation("string parameter expected: name")
            }
            // Un nom fait d'espaces s'affichait « [00:00]    : … » dans les exports.
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw TranscriberError.invalidOperation("the name must not be blank")
            }
            guard try speaker(id: speakerId) != nil else {
                throw TranscriberError.notFound("speaker \(speakerId)")
            }
            _ = try speakerOperations.rename(speakerId: speakerId, to: name)
            return "Speaker \(speakerId) renamed to \"\(name)\"."

        case "merge_speakers":
            let target = try int(arguments["into_speaker_id"], name: "into_speaker_id")
            // La fusion est irréversible : un identifiant illisible doit la faire échouer
            // entière plutôt que d'amputer la liste en silence, sans que l'agent puisse
            // constater l'écart avec ce qu'il a demandé.
            guard let rawSources = arguments["speaker_ids"] as? [Any] else {
                throw TranscriberError.invalidOperation(
                    "integer array parameter expected: speaker_ids")
            }
            let sources = try rawSources.map { try int($0, name: "speaker_ids") }
            var absorbed: [Int64] = []
            for id in sources where id != target && !absorbed.contains(id) { absorbed.append(id) }
            guard !absorbed.isEmpty else {
                throw TranscriberError.invalidOperation(
                    "no speaker to merge: speaker_ids must name speakers other than into_speaker_id")
            }
            try requireSameRecording(speakers: absorbed, survivor: target)
            _ = try speakerOperations.merge(speakerIds: absorbed, into: target)
            return "\(absorbed.count) speaker(s) merged into \(target)."

        case "reassign_segment":
            let segmentId = try int(arguments["segment_id"], name: "segment_id")
            // Clé absente ou `null` explicite : détachement voulu, l'équivalent du bouton
            // « No Speaker » de l'application. Toute autre valeur doit échouer : la traiter
            // comme un détachement retirerait son locuteur au segment sans que l'agent, qui
            // reçoit une confirmation, ait le moyen de s'en apercevoir.
            let requested = arguments["speaker_id"]
            let speakerId: Int64?
            if let requested, !(requested is NSNull) {
                speakerId = try int(requested, name: "speaker_id")
            } else {
                speakerId = nil
            }
            // Les identifiants sont globaux : « Speaker 1 » vaut 1 dans un fichier et 3 dans
            // l'autre. Rattacher un segment au locuteur d'un autre enregistrement mêlait deux
            // transcriptions, et un segment inexistant recevait une confirmation.
            guard let segment = try segment(id: segmentId) else {
                throw TranscriberError.notFound("segment \(segmentId)")
            }
            if let speakerId {
                guard let speaker = try speaker(id: speakerId) else {
                    throw TranscriberError.notFound("speaker \(speakerId)")
                }
                guard speaker.recordingId == segment.recordingId else {
                    throw TranscriberError.invalidOperation(
                        "speaker \(speakerId) belongs to recording \(speaker.recordingId), segment \(segmentId) to recording \(segment.recordingId)"
                    )
                }
            }
            _ = try speakerOperations.reassign(segmentIds: [segmentId], to: speakerId)
            if let speakerId {
                return "Segment \(segmentId) reassigned to speaker \(speakerId)."
            }
            return "Segment \(segmentId) detached from its speaker."

        case "list_people":
            let people = try VoiceLibrary(store: store).allPeople()
            return try json(
                people.map {
                    [
                        "id": $0.person.id ?? 0, "name": $0.person.name,
                        "recordings": $0.recordingCount, "speaking_time": $0.totalSpeakingTime,
                    ] as [String: Any]
                })

        case "export_transcript":
            let id = try int(arguments["recording_id"], name: "recording_id")
            let rawFormat = arguments["format"] as? String ?? "markdown"
            guard let format = ExportFormat(rawValue: rawFormat), !format.isBinary else {
                throw TranscriberError.invalidOperation("text format expected: \(rawFormat)")
            }
            guard let document = try store.loadDocument(recordingId: id) else {
                throw TranscriberError.notFound("recording \(id)")
            }
            // Frontière machine : dates et noms de langue en anglais, comme les libellés.
            var options = ExportOptions.default
            options.locale = Locale(identifier: "en_US_POSIX")
            return String(
                decoding: try TranscriptExporter.render(document, format: format, options: options),
                as: UTF8.self)

        default:
            throw TranscriberError.invalidOperation("unknown tool: \(tool)")
        }
    }

    /// Opérations de correction câblées pour un agent : le détail de leurs erreurs reste
    /// en anglais, comme le reste de la frontière MCP.
    var speakerOperations: SpeakerOperations {
        SpeakerOperations(store: store, errorAudience: .machine)
    }

    // MARK: - Contrôles avant écriture

    private func speaker(id: Int64) throws -> Speaker? {
        try store.database.read { db in try Speaker.fetchOne(db, key: id) }
    }

    private func segment(id: Int64) throws -> Segment? {
        try store.database.read { db in try Segment.fetchOne(db, key: id) }
    }

    /// Une fusion ne porte que sur des locuteurs existants d'un même enregistrement : sinon
    /// les segments d'un fichier passaient au locuteur d'un autre, son empreinte vocale se
    /// mêlait à celle du survivant, et l'agent recevait une confirmation.
    private func requireSameRecording(speakers ids: [Int64], survivor target: Int64) throws {
        let found = try store.database.read { db in
            try Speaker.filter(keys: ids + [target]).fetchAll(db)
        }
        guard let survivor = found.first(where: { $0.id == target }) else {
            throw TranscriberError.notFound("speaker \(target)")
        }
        let missing = ids.filter { id in !found.contains { $0.id == id } }
        guard missing.isEmpty else {
            throw TranscriberError.notFound(
                "speaker \(missing.map(String.init).joined(separator: ", "))")
        }
        let foreign = found.filter { $0.recordingId != survivor.recordingId }.compactMap(\.id)
        guard foreign.isEmpty else {
            throw TranscriberError.invalidOperation(
                "speaker \(foreign.map(String.init).joined(separator: ", ")) does not belong to recording \(survivor.recordingId), the recording of speaker \(target); only speakers of the same recording can be merged"
            )
        }
    }

    // MARK: - Description des outils

    static var toolNames: Set<String> {
        Set(toolDefinitions.compactMap { $0["name"] as? String })
    }

    static var toolDefinitions: [[String: Any]] { [
        [
            "name": "list_recordings",
            "description": "Lists the recordings in the local library.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
        ],
        [
            "name": "get_summary",
            "description": "Returns the stored summary of a recording, if one was generated or written.",
            "inputSchema": [
                "type": "object",
                "properties": ["recording_id": ["type": "integer"]],
                "required": ["recording_id"],
            ],
        ],
        [
            "name": "set_notes",
            "description": "Writes the free-form notes attached to a recording. The text replaces the existing notes, unless append is true, which adds it after them. Pass an empty string to clear them. The answer gives the previous notes.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "recording_id": ["type": "integer"], "notes": ["type": "string"],
                    "append": ["type": "boolean"],
                ],
                "required": ["recording_id", "notes"],
            ],
        ],
        [
            "name": "get_transcript",
            "description": "Returns the transcript of a recording as JSON: speakers and segments (id, speaker, start, end, text). Time-stamped words are left out unless include_words is true. A long transcript can be read in slices with offset and limit, counted in segments; next_offset is given while segments remain. To simply read a transcript, export_transcript in markdown is lighter.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "recording_id": ["type": "integer"],
                    "include_words": ["type": "boolean"],
                    "offset": ["type": "integer", "minimum": 0],
                    "limit": ["type": "integer", "minimum": 1],
                ],
                "required": ["recording_id"],
            ],
        ],
        [
            "name": "search",
            "description": "Full-text search across all transcripts and recording notes. Each result has a kind: segment, with its time and speaker, or note.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"], "limit": ["type": "integer", "minimum": 1],
                ],
                "required": ["query"],
            ],
        ],
        [
            "name": "list_speakers",
            "description": "Speaker statistics for a recording.",
            "inputSchema": [
                "type": "object",
                "properties": ["recording_id": ["type": "integer"]],
                "required": ["recording_id"],
            ],
        ],
        [
            "name": "rename_speaker",
            "description": "Renames a speaker; the new name appears throughout the document of its recording.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "speaker_id": ["type": "integer"], "name": ["type": "string"],
                ],
                "required": ["speaker_id", "name"],
            ],
        ],
        [
            "name": "merge_speakers",
            "description": "Merges speakers of one recording that were wrongly detected as distinct. Every speaker must belong to the recording of into_speaker_id. Speaker identifiers are global: list_speakers gives those of a recording. A merge cannot be undone from here.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "speaker_ids": ["type": "array", "items": ["type": "integer"]],
                    "into_speaker_id": ["type": "integer"],
                ],
                "required": ["speaker_ids", "into_speaker_id"],
            ],
        ],
        [
            "name": "reassign_segment",
            "description": "Assigns a segment to a different speaker of the same recording. Omit speaker_id, or pass null, to detach the segment from any speaker.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "segment_id": ["type": "integer"], "speaker_id": ["type": "integer"],
                ],
                "required": ["segment_id"],
            ],
        ],
        [
            "name": "list_people",
            "description": "Lists the people in the voice library.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
        ],
        [
            "name": "export_transcript",
            "description": "Exports a transcript in a text format (txt, markdown, json, srt, vtt, csv, tsv, rttm, fcpxml, premiereMarkers).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "recording_id": ["type": "integer"], "format": ["type": "string"],
                ],
                "required": ["recording_id"],
            ],
        ],
    ] }

    // MARK: - Entrées et sorties

    func int(_ value: Any?, name: String) throws -> Int64 {
        // JSONSerialization rend `true` sous la forme d'un NSNumber qui se lit aussi comme
        // l'entier 1 : sans ce contrôle, un booléen passerait pour un identifiant.
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            throw TranscriberError.invalidOperation("integer parameter expected: \(name)")
        }
        if let number = value as? Int64 { return number }
        if let number = value as? Int { return Int64(number) }
        if let number = value as? Double, number.rounded() == number, abs(number) < 9e15 {
            return Int64(number)
        }
        if let text = value as? String, let number = Int64(text) { return number }
        throw TranscriberError.invalidOperation("integer parameter expected: \(name)")
    }

    func optionalInt(_ value: Any?, name: String, minimum: Int64) throws -> Int64? {
        guard let value, !(value is NSNull) else { return nil }
        let number = try int(value, name: name)
        guard number >= minimum else {
            throw TranscriberError.invalidOperation("\(name) must be at least \(minimum)")
        }
        return number
    }

    func bool(_ value: Any?, name: String) throws -> Bool? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        throw TranscriberError.invalidOperation("boolean parameter expected: \(name)")
    }

    static func plainSnippet(_ snippet: String) -> String {
        snippet.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
    }

    func json(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    func emit(_ object: [String: Any]) {
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.withoutEscapingSlashes])
        else { return }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }

    /// Message d'erreur du protocole, volontairement non localisé : la frontière MCP
    /// s'adresse à un agent, pas à l'utilisateur, et doit rester identique quelle que
    /// soit la langue de l'interface. Reprend donc le texte anglais de `TranscriberError`
    /// sans passer par `localizedDescription`. Le détail glissé dans le message vient
    /// des outils appelés ici, qui le produisent en anglais pour un agent : les opérations
    /// sur les locuteurs via `speakerOperations`, les autres branches en littéral anglais.
    func protocolMessage(for failure: TranscriberError) -> String {
        switch failure {
        case .unsupportedFile(let url): return "Unsupported format: \(url.lastPathComponent)"
        case .noAudioTrack(let url): return "No audio track in \(url.lastPathComponent)"
        case .audioDecodingFailed(let detail): return "Cannot read audio: \(detail)"
        case .modelUnavailable(let name): return "Model unavailable: \(name)"
        case .engineFailure(let detail): return "Engine failure: \(detail)"
        case .contentRefused:
            return "The system language model declined to analyze this content"
        case .cancelled: return "Processing cancelled"
        case .notFound(let what): return "Not found: \(what)"
        case .invalidOperation(let detail): return "Operation not possible: \(detail)"
        case .streamImportFailed(let detail): return "Import from the address failed: \(detail)"
        // Fichier absent ou illisible, modèle manquant : en anglais comme les autres cas, le
        // serveur MCP n'étant pas traduit.
        case .fileMissing(let url): return "File not found: \(url.lastPathComponent)"
        case .unreadableMedia(let url, let detail):
            return "Cannot read \(url.lastPathComponent)" + (detail.map { ": \($0)" } ?? "")
        case .ffmpegMissing(let url):
            return "FFmpeg is needed to read \(url.lastPathComponent) and was not found"
        case .modelNotInstalled(_, let id): return "Model not installed: \(id)"
        case .unknownModel(let id): return "Unknown model: \(id)"
        }
    }

    func errorResponse(id: Any?, code: Int, message: String) -> [String: Any] {
        var payload: [String: Any] = [
            "jsonrpc": "2.0", "error": ["code": code, "message": message],
        ]
        payload["id"] = id ?? NSNull()
        return payload
    }
}
