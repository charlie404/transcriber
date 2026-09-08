import Foundation

/// Serveur MCP local (AUT-04) : expose la bibliothèque à un agent qui tourne sur la machine,
/// en JSON-RPC 2.0 sur l'entrée et la sortie standard.
///
/// Aucune socket réseau n'est ouverte : seul un processus lancé par l'utilisateur peut
/// dialoguer avec ce serveur.
public struct MCPServer: Sendable {

    public static let protocolVersion = "2024-11-05"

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
            guard let data = line.data(using: .utf8),
                let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                emit(errorResponse(id: nil, code: -32700, message: "Invalid JSON"))
                continue
            }
            guard let method = request["method"] as? String else { continue }
            let id = request["id"]
            let params = request["params"] as? [String: Any] ?? [:]

            // Une notification (sans identifiant) n'attend pas de réponse.
            if id == nil, method.hasPrefix("notifications/") { continue }

            do {
                let result = try handle(method: method, params: params)
                if let id { emit(["jsonrpc": "2.0", "id": id, "result": result]) }
            } catch let failure as TranscriberError {
                emit(errorResponse(id: id, code: -32000, message: protocolMessage(for: failure)))
            } catch {
                // Erreur interne : on rapporte la forme brute plutôt que
                // `localizedDescription`, qui suivrait la langue de l'interface.
                emit(errorResponse(id: id, code: -32603, message: String(describing: error)))
            }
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
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let text = try call(tool: name, arguments: arguments)
            return ["content": [["type": "text", "text": text]]]
        case "ping":
            return [:] as [String: Any]
        default:
            throw TranscriberError.invalidOperation("unknown method: \(method)")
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
            guard let document = try store.loadDocument(recordingId: id) else {
                throw TranscriberError.notFound("recording \(id)")
            }
            return String(
                decoding: try TranscriptExporter.render(document, format: .json), as: UTF8.self)

        case "search":
            let query = arguments["query"] as? String ?? ""
            let hits = try store.search(query, limit: (arguments["limit"] as? Int) ?? 40)
            return try json(
                hits.map {
                    [
                        "recording_id": $0.recordingId, "recording": $0.recordingTitle,
                        "speaker": $0.speakerName ?? "", "start": $0.start,
                        "text": $0.snippet.replacingOccurrences(of: "⟦", with: "")
                            .replacingOccurrences(of: "⟧", with: ""),
                    ] as [String: Any]
                })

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
            guard try store.recording(id: id) != nil else {
                throw TranscriberError.notFound("recording \(id)")
            }
            // Un argument absent n'est pas un effacement : sans cette garde, un appel
            // maladroit viderait des notes qu'aucune annulation ne rendrait.
            guard let notes = arguments["notes"] as? String else {
                throw TranscriberError.invalidOperation(
                    "set_notes requires a notes argument; pass an empty string to clear them")
            }
            try store.updateNotes(recordingId: id, notes: notes)
            return try json(["recording_id": id, "notes": notes ?? ""] as [String: Any])

        case "list_speakers":
            let id = try int(arguments["recording_id"], name: "recording_id")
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
            guard let name = arguments["name"] as? String, !name.isEmpty else {
                throw TranscriberError.invalidOperation("missing name")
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
            _ = try speakerOperations.merge(speakerIds: sources, into: target)
            return "\(sources.count) speaker(s) merged into \(target)."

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
            return String(
                decoding: try TranscriptExporter.render(document, format: format), as: UTF8.self)

        default:
            throw TranscriberError.invalidOperation("unknown tool: \(tool)")
        }
    }

    /// Opérations de correction câblées pour un agent : le détail de leurs erreurs reste
    /// en anglais, comme le reste de la frontière MCP.
    var speakerOperations: SpeakerOperations {
        SpeakerOperations(store: store, errorAudience: .machine)
    }

    // MARK: - Description des outils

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
            "description": "Writes the free-form notes attached to a recording. Pass an empty string to clear them.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "recording_id": ["type": "integer"], "notes": ["type": "string"],
                ],
                "required": ["recording_id"],
            ],
        ],
        [
            "name": "get_transcript",
            "description": "Returns the complete transcript of a recording, with speakers, segments and time-stamped words.",
            "inputSchema": [
                "type": "object",
                "properties": ["recording_id": ["type": "integer"]],
                "required": ["recording_id"],
            ],
        ],
        [
            "name": "search",
            "description": "Full-text search across all transcripts.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"], "limit": ["type": "integer"],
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
            "description": "Renames a speaker; the change is propagated throughout the whole document.",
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
            "description": "Merges several speakers that were wrongly detected as distinct.",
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
            "description": "Assigns a segment to a different speaker. Omit speaker_id, or pass null, to detach the segment from any speaker.",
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
            "description": "Exports a transcript in a text format (txt, markdown, json, srt, vtt, csv, tsv, rttm).",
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
        if let number = value as? Int64 { return number }
        if let number = value as? Int { return Int64(number) }
        if let number = value as? Double { return Int64(number) }
        if let text = value as? String, let number = Int64(text) { return number }
        throw TranscriberError.invalidOperation("integer parameter expected: \(name)")
    }

    func json(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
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
