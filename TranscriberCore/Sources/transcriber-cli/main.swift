import Foundation
import TranscriberCore

// Interface en ligne de commande (AUT-01, AUT-02) : les mêmes capacités que l'application,
// avec une sortie JSON pour le chaînage. La résolution des réglages et ce qui se teste vivent
// dans le cœur (`CommandLineConfiguration`, `CommandLineSupport`) : rien de ce qui reste ici
// n'est atteint par la suite de tests.

typealias Configuration = CommandLineConfiguration

enum CLIError: LocalizedError {
    case usage(String)
    var errorDescription: String? {
        switch self {
        case .usage(let detail): return detail
        }
    }
}

// MARK: - Sortie

func printError(_ message: String) {
    FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
}

/// Message de service sur la sortie d'erreur, pour ne pas polluer un chaînage.
func printNotice(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

func printJSON(_ object: Any) {
    guard let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else { return }
    print(String(decoding: data, as: UTF8.self))
}

/// Message d'une erreur, complété quand un modèle manque : le téléchargement est désormais
/// coupé par défaut, et l'erreur seule ne disait pas comment l'obtenir.
func describe(_ error: Error, downloadsAllowed: Bool) -> String {
    var message = error.localizedDescription
    if let failure = error as? TranscriberError, case .modelUnavailable = failure,
        !downloadsAllowed
    {
        message +=
            "\nInstall it with `transcriber models install <id>` (see `transcriber models`),"
            + " or pass --allow-downloads."
    }
    return message
}

/// Termine le processus comme l'aurait fait le signal reçu.
///
/// Un shell qui attend la commande distingue ainsi l'interruption d'une erreur : une boucle
/// `for f in *.wav; do transcriber transcribe "$f"; done` s'arrête au premier Ctrl-C, ce
/// qu'un simple code de sortie 130 ne déclenche pas.
func terminate(by signalNumber: Int32) -> Never {
    fflush(nil)
    signal(signalNumber, SIG_DFL)
    kill(getpid(), signalNumber)
    // Le signal est livré à un fil qui ne le bloque pas, pas forcément à celui-ci : la
    // sortie ordinaire ne sert qu'au cas où aucun fil ne le recevrait.
    sleep(1)
    exit(128 + signalNumber)
}

/// Liste coupée en lignes de 80 colonnes au plus, chaque ligne précédée de `indent`.
func wrappedList(_ items: [String], indent: String) -> String {
    var lines: [String] = []
    var current = ""
    for item in items {
        let piece = item == items.last ? item : item + ","
        if !current.isEmpty, indent.count + current.count + 1 + piece.count > 80 {
            lines.append(indent + current)
            current = piece
        } else {
            current = current.isEmpty ? piece : current + " " + piece
        }
    }
    if !current.isEmpty { lines.append(indent + current) }
    return lines.joined(separator: "\n")
}

/// Aide de la commande. Les listes de modèles, de gabarits, de variables et de clés viennent
/// du code, pour que l'aide ne puisse pas promettre autre chose que ce qui est accepté.
let usage = """
    transcriber: local transcription and diarization

    USAGE
      transcriber transcribe <file|folder>...      Transcribe new or interrupted files
      transcriber list                             List the library
      transcriber search <query>                   Full-text search in transcripts and notes
      transcriber export <id>                      Export a transcript
      transcriber templates                        List the export templates
      transcriber speakers <id>                    Per-speaker statistics
      transcriber identify <id> [--apply]          Speaker names read from the transcript
      transcriber notes <id> [--set <text>|--clear]  Free-form notes attached to a recording
      transcriber summarize <id>                   Summary from the local model
      transcriber digest <id>                      Decisions, actions and questions
      transcriber chapters <id>                    Split into chapters
      transcriber semantic index [id]              Index transcripts for search by meaning
      transcriber semantic search <query>          Search by meaning
      transcriber compare <id> --with <model>      Compare two models on the same audio
      transcriber enhance <id>                     Level the loudness, reduce the noise
      transcriber record [output]                  Record microphone and/or system audio
      transcriber recover                          Add interrupted recordings to the library
      transcriber download <address>               Fetch the audio of an address (yt-dlp)
      transcriber downloader [install|remove]      Install or remove the yt-dlp binary
      transcriber models [install|remove] [id]     Manage models
      transcriber folders                          Folder tree of the library
      transcriber tags                             Tags and their use
      transcriber purge --older-than <days>        Delete old audio files, keep transcripts
      transcriber network                          List every connection the app can open
      transcriber mcp                              MCP server on standard input/output

    TRANSCRIPTION
      --model <id>              Transcription model, one of:
    \(wrappedList(Configuration.transcriptionModelIds, indent: String(repeating: " ", count: 28)))
      --language <code>         Force the language (fr, en, de…)
      --speakers <n>            Expected number of speakers
      --threshold <0-1>         Voice clustering threshold
      --min-duration-on <s>     Minimum speech turn
      --min-duration-off <s>    Silence bridged inside a turn
      --voice-threshold <0-1>   Minimum similarity to reuse a known person
      --no-voice-library        Do not match the known voices
      --remove-fillers          Remove the filler words
      --skip-silence            Skip the silences (faster transcription)
      --no-language-repair      Do not retry the passages that drifted into another language
      --repair-fragment <s>     Longest passage retried in one piece (default 6)
      --repair-threshold <0-1>  Share of a segment that must look foreign to retry it
      --normalize               Level the loudness before transcription
      --denoise                 Reduce the background noise before transcription
      --compute-units <cpu|ane|gpu|all>   Choose the inference hardware
      --force                   Transcribe again a file that already has a transcript,
                                replacing it and its corrections
      --allow-downloads         Download a missing model (never done otherwise)
      --offline                 Never download a model (the default)

    OUTPUT
      --format <\(ExportFormat.allCases.map(\.rawValue).joined(separator: "|"))>
      --output, -o <path>       Output file, or folder when several files are written
      --template <id|name|file> Export template, built in:
    \(wrappedList(TemplateExporter.builtins.map(\.id), indent: String(repeating: " ", count: 28)))
                                or a file of the Templates folder of the workspace
                                (see `transcriber templates`)
      --json                    JSON output for chaining; transcribe always prints an array
      --quiet, -q               No progress and no engine logs

    OTHER OPTIONS
      --workspace <path>        Library location
      --with <model>            Second model for the comparison
      --sources <mic|system|both>   Recording sources
      --seconds <n>             Recording duration; otherwise Return or Ctrl-C stops
      --apply                   identify: write the proposed names
      --candidates <names>      identify: participants, separated by commas
      --set <text>              notes: replace the notes
      --clear                   notes: delete the notes
      --older-than <days>       purge: age of the audio files to delete

    CONFIGURATION
      Resolution order: option, environment variable, configuration file, default value.
      Environment variables:
    \(wrappedList(Configuration.environmentVariables, indent: "      "))
      Configuration file: ~/.config/transcriber/config.json, or the file named by
      TRANSCRIBER_CONFIG. A JSON object whose keys are:
    \(wrappedList(Configuration.fileKeys, indent: "      "))
    """

// MARK: - Exécution

@main
struct CLI {
    /// Commandes qui lisent la bibliothèque, et donc ouvrent l'espace de travail.
    static let libraryCommands: Set<String> = [
        "transcribe", "list", "search", "export", "templates", "speakers", "record", "recover",
        "download", "downloader", "enhance", "chapters", "semantic", "compare", "summarize",
        "digest", "identify", "notes", "folders", "tags", "purge", "mcp",
    ]

    static func main() async {
        // Une copie de la commande posée loin de l'application ne trouve pas les ressources du
        // cœur, et l'accesseur de SwiftPM arrêterait le programme au premier texte traduit. On
        // passe la main à la commande embarquée dans l'application installée, sinon on le dit.
        if let target = CoreResources.commandLineRelaunchTarget() {
            execv(target.path, CommandLine.unsafeArgv)
        }
        guard CoreResources.moduleResourcesReachable else {
            printError(
                "Transcriber's resources were not found next to this command. Install "
                    + "Transcriber.app, then use Transcriber ▸ Install Command Line Tool.")
            exit(1)
        }
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else {
            print(usage)
            exit(0)
        }
        // L'aide est traitée avant l'ouverture de l'espace de travail : elle ne dépend ni du
        // disque ni de la base, et une sonde d'installation qui la consulte sous `set -e` n'a
        // pas à recevoir un code d'échec.
        if command == "help" || command == "--help" || command == "-h" {
            print(usage)
            exit(0)
        }
        guard !command.hasPrefix("-") else {
            printError("unknown option: \(command)")
            print(usage)
            exit(1)
        }
        arguments.removeFirst()

        var downloadsAllowed = false
        do {
            let (config, positional) = try Configuration.resolve(arguments: arguments)
            // Le verrou doit être posé avant que le moindre chargeur FluidAudio ne soit
            // touché : au-delà, un modèle absent serait déjà parti en téléchargement.
            downloadsAllowed = config.allowDownloads
            // Les modèles vivent dans l'espace de travail choisi, comme pour l'application :
            // sans cela, la commande les cherchait et les écrivait dans l'espace par défaut.
            ModelCatalog.useModelsDirectory(config.workspace.modelsDirectory)
            ModelCatalog.setDownloadsAllowed(config.allowDownloads)

            // Ces commandes ne lisent pas la bibliothèque : elles n'ont pas à créer ni à
            // ouvrir un espace de travail.
            switch command {
            case "network":
                network(config)
                return
            case "models":
                try await models(positional, config)
                return
            default:
                break
            }
            // Une commande mal tapée ne doit pas créer d'espace de travail au passage.
            guard libraryCommands.contains(command) else {
                printError("unknown command: \(command)")
                print(usage)
                exit(1)
            }

            let workspace = config.workspace
            try workspace.prepare()
            let database = try AppDatabase.open(at: workspace.databaseURL)
            let store = LibraryStore(database: database)

            switch command {
            case "transcribe": try await transcribe(positional, config, store, workspace)
            case "list": try list(config, store)
            case "search": try search(positional, config, store)
            case "export": try export(positional, config, store, workspace)
            case "templates": templates(config, workspace)
            case "speakers": try speakers(positional, config, store)
            case "record": try await record(positional, config, store, workspace)
            case "recover": try recover(config, store, workspace)
            case "download": try await download(positional, config, store, workspace)
            case "downloader": try await downloader(positional, config, workspace)
            case "enhance": try enhance(positional, config, store, workspace)
            case "chapters": try chapters(positional, config, store)
            case "semantic": try semantic(positional, config, store)
            case "compare": try await compare(positional, config, store)
            case "summarize": try await summarize(positional, config, store)
            case "digest": try await digest(positional, config, store)
            case "identify": try await identify(positional, config, store)
            case "notes": try notes(positional, config, store)
            case "folders": try folders(config, store)
            case "tags": try tags(config, store)
            case "purge": try purge(config, store, workspace)
            case "mcp": try MCPServer(store: store, workspace: workspace).run()
            default:
                printError("unknown command: \(command)")
                print(usage)
                exit(1)
            }
        } catch {
            printError(describe(error, downloadsAllowed: downloadsAllowed))
            exit(1)
        }
    }

    // MARK: Commandes

    static func transcribe(
        _ paths: [String], _ config: Configuration, _ store: LibraryStore, _ workspace: Workspace
    ) async throws {
        guard !paths.isEmpty else { throw CLIError.usage("specify at least one file") }
        try requireLanguageSupport(modelId: config.asrModelId, language: config.language)
        // Contrôlé avant tout travail : un format binaire passé par le texte de la sortie
        // standard donnait une archive illisible, avec un code de succès.
        if config.format.isBinary, config.output == nil, !config.json {
            throw CLIError.usage("this format requires a file output (--output)")
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }

        let importer = MediaImporter(store: store, workspace: workspace)
        let result = await importer.import(urls)
        for rejection in result.rejected {
            printError("\(rejection.url.lastPathComponent): \(rejection.reason)")
        }

        let recordings = result.imported + result.duplicates
        guard !recordings.isEmpty else { throw CLIError.usage("no usable file") }

        let pipeline = TranscriptionPipeline(
            store: store,
            workspace: workspace,
            transcriptionEngine: ParakeetEngine(
                modelId: config.asrModelId, computeUnits: config.computeUnits),
            diarizationEngine: FluidDiarizationEngine(computeUnits: config.computeUnits))

        // Avec --json, la sortie standard porte tout : -o ne désigne rien à créer.
        let target =
            config.json ? nil : config.output.map { outputTarget($0, fileCount: recordings.count) }
        if let target {
            try FileManager.default.createDirectory(
                at: target.isDirectory ? target.url : target.url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        // Les noms se départagent dans le lot ; un fichier déjà présent est remplacé, ce
        // qu'on attend en relançant la même commande.
        var namer = BatchFileNamer()
        var outputs: [[String: Any]] = []
        var failures = 0

        // Ctrl-C, `kill` ou la fermeture du terminal remettent en ordre l'enregistrement en
        // cours avant d'arrêter le processus, au lieu de le laisser « en cours ».
        let silencer = StandardErrorSilencer()
        let interruption = TranscriptionInterruptGuard(store: store)
        interruption.arm { signalNumber, outcome, title in
            silencer.restore()
            let name = title ?? "The recording"
            let detail: String
            switch outcome {
            case .restored: detail = " \(name) keeps the transcript it had before."
            case .cancelled:
                detail = " \(name) was not transcribed to the end; run the command again to resume."
            case .cancelledAfterWriting:
                detail =
                    " \(name) has its new transcript, but its processing did not finish; run the command again with --force to finish it."
            case .untouched: detail = ""
            }
            // Le saut de ligne referme la ligne de progression, réécrite sur place.
            fputs("\(config.quiet ? "" : "\n")Interrupted.\(detail)\n", stderr)
            terminate(by: signalNumber)
        }
        defer { interruption.disarm() }

        for recording in recordings {
            guard let id = recording.id else { continue }
            let existing = try store.loadDocument(recordingId: id)
            let corrections = existing.map(ManualCorrections.detect(in:)) ?? .none
            let decision = BatchTranscriptionDecision.decide(
                for: recording, existing: existing, force: config.force)
            switch decision {
            case .keepExisting:
                if !config.quiet {
                    printNotice(
                        "\(recording.title): already transcribed, kept as it is (pass --force to transcribe it again)"
                    )
                }
            case .keepUnfinished:
                if !config.quiet {
                    let kept =
                        corrections.isEmpty
                        ? "The transcript already there is kept."
                        : "The transcript already there is kept, with its manual corrections: \(corrections.commandLineDescription)."
                    printNotice(
                        "\(recording.title): an earlier transcription did not finish. \(kept) Pass --force to transcribe it again."
                    )
                }
            case .transcribe, .retranscribe:
                let previous = decision == .retranscribe ? existing : nil
                if previous != nil, !corrections.isEmpty {
                    printNotice(
                        "Warning: \(recording.title) carries manual corrections: \(corrections.commandLineDescription). Transcribing it again replaces them."
                    )
                }
                if !config.quiet { printNotice("→ \(recording.title)") }
                var options = config.processingOptions
                options.resume = true

                let reporter = ProgressReporter(quiet: config.quiet)
                if config.quiet { silencer.silence() }
                interruption.begin(recordingId: id, title: recording.title, previous: previous)
                do {
                    try await pipeline.process(
                        recordingId: id, options: options,
                        progress: { progress in reporter.report(progress) })
                    interruption.end()
                    silencer.restore()
                    reporter.finish()
                } catch {
                    if let previous {
                        _ = try? BatchTranscription.restoreAfterFailedRetranscription(
                            previous.recording, segmentIds: previous.segments.compactMap(\.id),
                            store: store)
                    }
                    interruption.end()
                    silencer.restore()
                    reporter.finish()
                    // Un fichier en échec n'arrête plus le lot : les suivants sont traités,
                    // et le code de sortie dit qu'il y a eu un échec.
                    printError(
                        "\(recording.title): \(describe(error, downloadsAllowed: config.allowDownloads))")
                    failures += 1
                    continue
                }
            }

            guard let document = try store.loadDocument(recordingId: id) else { continue }
            if config.json {
                outputs.append(try jsonObject(for: document))
            } else if let target {
                let destination =
                    target.isDirectory
                    ? target.url.appendingPathComponent(
                        namer.uniqueName(
                            base: TranscriptExporter.sanitize(document.recording.title),
                            fileExtension: config.format.fileExtension))
                    : target.url
                try TranscriptExporter.write(
                    document, format: config.format, options: config.exportOptions, to: destination)
                if !config.quiet { print(destination.path) }
            } else {
                let data = try TranscriptExporter.render(
                    document, format: config.format, options: config.exportOptions)
                print(String(decoding: data, as: UTF8.self))
            }
        }
        // Toujours un tableau, même pour un seul fichier : un script ne doit pas changer de
        // lecture selon le nombre de fichiers d'un dossier.
        if config.json { printJSON(outputs) }
        if failures > 0 {
            throw CLIError.usage("\(failures) file(s) could not be transcribed")
        }
    }

    /// Destination de `-o` : un dossier quand plusieurs fichiers sortent, quand le chemin
    /// désigne déjà un dossier ou se termine par « / » ; un fichier sinon.
    static func outputTarget(_ path: String, fileCount: Int) -> (url: URL, isDirectory: Bool) {
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return (url, fileCount > 1 || path.hasSuffix("/") || (exists && isDirectory.boolValue))
    }

    static func list(_ config: Configuration, _ store: LibraryStore) throws {
        let recordings = try store.allRecordings()
        if config.json {
            printJSON(
                recordings.map { recording in
                    [
                        "id": recording.id ?? 0,
                        "title": recording.title,
                        "path": recording.sourcePath,
                        "duration": recording.duration,
                        "status": recording.status.rawValue,
                        "language": recording.language ?? "",
                    ] as [String: Any]
                })
            return
        }
        for recording in recordings {
            let duration = TranscriptExporter.timecode(recording.duration, includeMilliseconds: false)
            print("\(recording.id ?? 0)\t\(duration)\t\(recording.status.rawValue)\t\(recording.title)")
        }
    }

    static func search(_ terms: [String], _ config: Configuration, _ store: LibraryStore) throws {
        let query = terms.joined(separator: " ")
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CLIError.usage("specify a query") }
        guard trimmed.count >= 2 else {
            throw CLIError.usage("the query must contain at least 2 characters")
        }
        let hits = try store.search(query)
        // Les notes sont annoncées cherchables : elles l'étaient dans l'application, pas ici.
        let notes = try store.searchNotes(query)
        func plain(_ snippet: String) -> String {
            snippet.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
        }
        if config.json {
            let segments = hits.map { hit in
                [
                    "kind": "segment",
                    "recordingId": hit.recordingId,
                    "recording": hit.recordingTitle,
                    "speaker": hit.speakerName ?? "",
                    "start": hit.start,
                    "text": plain(hit.snippet),
                ] as [String: Any]
            }
            let found = notes.map { note in
                [
                    "kind": "note", "recordingId": note.recordingId,
                    "recording": note.recordingTitle, "text": plain(note.snippet),
                ] as [String: Any]
            }
            printJSON(segments + found)
            return
        }
        for hit in hits {
            let time = TranscriptExporter.timecode(hit.start, includeMilliseconds: false)
            print("\(hit.recordingTitle)\t\(time)\t\(hit.speakerName ?? "-")\t\(hit.snippet)")
        }
        for note in notes { print("\(note.recordingTitle)\t-\t(notes)\t\(note.snippet)") }
    }

    static func export(
        _ arguments: [String], _ config: Configuration, _ store: LibraryStore,
        _ workspace: Workspace
    ) throws {
        let document = try requireDocument(arguments, store)
        let destination = config.output.map { URL(fileURLWithPath: $0) }
        if let destination {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if let reference = config.templateReference {
            let template = try resolveTemplate(reference, in: workspace)
            let text = TemplateExporter.render(
                template, document: document, locale: config.exportOptions.locale)
            if let destination {
                try Data(text.utf8).write(to: destination, options: .atomic)
            } else {
                print(text)
            }
            return
        }
        let data = try TranscriptExporter.render(
            document, format: config.format, options: config.exportOptions)
        if let destination {
            try data.write(to: destination, options: .atomic)
        } else if config.format.isBinary {
            throw CLIError.usage("this format requires a file output (--output)")
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    /// Gabarit désigné par son identifiant, son nom, son fichier dans `Templates`, ou un
    /// chemin vers un fichier.
    static func resolveTemplate(_ reference: String, in workspace: Workspace) throws
        -> TemplateExporter.Template
    {
        if let template = TemplateExporter.template(matching: reference, in: workspace) {
            return template
        }
        let url = URL(fileURLWithPath: reference)
        if FileManager.default.fileExists(atPath: url.path) {
            return try TemplateExporter.template(at: url)
        }
        throw CLIError.usage(
            "unknown template: \(reference) (run `transcriber templates` to list them)")
    }

    /// Gabarits utilisables avec `export --template`.
    static func templates(_ config: Configuration, _ workspace: Workspace) {
        let templates = TemplateExporter.availableTemplates(in: workspace)
        if config.json {
            printJSON(
                templates.map {
                    [
                        "id": $0.id, "name": $0.name, "extension": $0.fileExtension,
                        "builtin": $0.isBuiltin, "path": $0.fileURL?.path ?? "",
                    ] as [String: Any]
                })
            return
        }
        for template in templates {
            print(
                "\(template.id)\t\(template.fileExtension)\t\(template.fileURL?.path ?? "built-in")")
        }
        printNotice("Your own templates go in \(workspace.templatesDirectory.path)")
    }

    static func speakers(_ arguments: [String], _ config: Configuration, _ store: LibraryStore) throws {
        let id = try requireRecording(arguments, store)
        let statistics = try store.statistics(recordingId: id)
        if config.json {
            printJSON(
                statistics.map { stat in
                    [
                        "id": stat.speakerId, "name": stat.name, "speakingTime": stat.speakingTime,
                        "turns": stat.turnCount, "words": stat.wordCount,
                        "wordsPerMinute": stat.wordsPerMinute,
                    ] as [String: Any]
                })
            return
        }
        for stat in statistics {
            let time = TranscriptExporter.timecode(stat.speakingTime, includeMilliseconds: false)
            print("\(stat.name)\t\(time)\t\(stat.turnCount) turns\t\(Int(stat.wordsPerMinute)) words/min")
        }
    }

    static func models(_ arguments: [String], _ config: Configuration) async throws {
        let action = arguments.first ?? "list"
        switch action {
        case "list":
            let states = ModelCatalog.states()
            if config.json {
                printJSON(
                    states.map { state in
                        [
                            "id": state.id, "name": state.descriptor.name,
                            "installed": state.isInstalled, "bytes": state.sizeOnDiskBytes,
                            "path": state.descriptor.directory.path,
                        ] as [String: Any]
                    })
                return
            }
            for state in states {
                let size = fileSize(state.sizeOnDiskBytes)
                print(
                    "\(state.isInstalled ? "✓" : "·") \(state.id)\t\(state.descriptor.name)\t\(state.isInstalled ? size : "\(state.descriptor.approximateSizeMB) MB to download")"
                )
            }
        case "install", "remove":
            guard let id = arguments.dropFirst().first,
                let descriptor = ModelCatalog.descriptors.first(where: { $0.id == id })
            else {
                throw CLIError.usage(
                    "specify the model identifier: \(ModelCatalog.descriptors.map(\.id).joined(separator: ", "))"
                )
            }
            if action == "install" {
                try await ModelCatalog.install(descriptor)
                print("Model installed: \(descriptor.name)")
            } else {
                try ModelCatalog.remove(descriptor)
                print("Model removed: \(descriptor.name)")
            }
        default:
            throw CLIError.usage("unknown action: \(action)")
        }
    }

    // MARK: Enregistrement et récupération

    static func record(
        _ arguments: [String], _ config: Configuration, _ store: LibraryStore,
        _ workspace: Workspace
    ) async throws {
        let sources = config.recordSources
        let destination = arguments.first.map { URL(fileURLWithPath: $0) }
            ?? RecordingFileNaming.newRecordingURL(in: workspace.recordingsDirectory)

        // Sans terminal pour l'arrêter, une session lancée sans `--seconds` serait
        // interrompue aussitôt par un `readLine()` qui rend nil. Le contrôle précède le
        // démarrage de la capture : sinon un fichier quasi vide entrerait en bibliothèque
        // et le script croirait avoir enregistré.
        guard config.recordSeconds != nil || isatty(FileHandle.standardInput.fileDescriptor) == 1
        else {
            throw CLIError.usage("--seconds is required when standard input is not a terminal")
        }

        // Ctrl-C et `kill` arrêtent la capture au lieu de tuer le processus : l'en-tête du
        // fichier est écrit et l'enregistrement entre en bibliothèque comme avec Entrée.
        let waiter = CaptureStopWaiter()
        waiter.arm()
        defer { waiter.disarm() }

        let session = RecordingSession(destination: destination, sources: sources)
        try await session.start()
        let pointer = CaptureRecovery.beginPointer(to: destination, in: workspace, sources: sources)
        printNotice("Recording to \(destination.path)…")
        if config.recordSeconds == nil { printNotice("Press Return or Ctrl-C to stop.") }

        _ = await waiter.wait(seconds: config.recordSeconds)
        let result = try await session.stop()
        CaptureRecovery.endPointer(pointer)

        let recording = try store.insert(
            Recording.capture(
                at: result.url, duration: result.duration, startedAt: result.startedAt,
                channelMode: result.isChannelSeparated ? .separatedSources : .mixed))
        if config.json {
            printJSON([
                "id": recording.id ?? 0, "path": result.url.path, "duration": result.duration,
                "channelSeparated": result.isChannelSeparated,
            ] as [String: Any])
        } else {
            print(result.url.path)
        }
    }

    /// Verse en bibliothèque les captures qu'un arrêt brutal a laissées sans ligne en base.
    static func recover(_ config: Configuration, _ store: LibraryStore, _ workspace: Workspace)
        throws
    {
        let restored = try CaptureRecovery.restoreAll(in: workspace, store: store)
        if config.json {
            printJSON(
                restored.map {
                    [
                        "id": $0.recording.id ?? 0, "path": $0.recording.sourcePath,
                        "duration": $0.recording.duration, "duplicate": $0.alreadyInLibrary,
                    ] as [String: Any]
                })
            return
        }
        if restored.isEmpty {
            printNotice("No interrupted recording to recover.")
            return
        }
        for item in restored {
            let duration = TranscriptExporter.timecode(
                item.recording.duration, includeMilliseconds: false)
            print("\(item.recording.id ?? 0)\t\(duration)\t\(item.recording.sourcePath)")
        }
    }

    /// Nom de fichier par défaut d'un enregistrement lancé depuis la ligne de commande.
    ///
    static func download(
        _ arguments: [String], _ config: Configuration, _ store: LibraryStore,
        _ workspace: Workspace
    ) async throws {
        guard let address = arguments.first else {
            throw CLIError.usage("specify an address")
        }
        let importer = StreamImporter(toolsDirectory: workspace.toolsDirectory)
        let url = try await importer.download(address, into: workspace.recordingsDirectory)
        let result = await MediaImporter(store: store, workspace: workspace).import([url])
        for rejection in result.rejected {
            printError("\(rejection.url.lastPathComponent): \(rejection.reason)")
        }
        // Un second appel sur la même adresse retombe sur le même fichier : yt-dlp ne le
        // retélécharge pas, son empreinte est inchangée et l'import le classe en doublon. On
        // rend alors l'enregistrement déjà en base, pour qu'un script chaînant sur la sortie
        // récupère toujours un identifiant plutôt que rien.
        guard let recording = result.imported.first ?? result.duplicates.first else {
            throw CLIError.usage("no usable file")
        }
        let isDuplicate = result.imported.isEmpty
        // Pour un doublon, c'est le chemin de l'enregistrement existant qu'il faut afficher :
        // rendre son identifiant avec le chemin du fichier fraîchement récupéré ferait
        // travailler le script sur deux choses différentes.
        let path = isDuplicate ? recording.sourcePath : url.path
        if config.json {
            printJSON(
                ["id": recording.id ?? 0, "path": path, "duplicate": isDuplicate]
                    as [String: Any])
        } else {
            print("\(recording.id ?? 0)\t\(path)")
        }
    }

    /// Gère le binaire yt-dlp que l'application installe dans l'espace de travail.
    ///
    /// La ligne de commande la propose comme l'interface graphique : sans elle, le message
    /// d'invite promettrait une installation qu'aucune commande ne rendrait possible ici.
    static func downloader(
        _ arguments: [String], _ config: Configuration, _ workspace: Workspace
    ) async throws {
        let action = arguments.first ?? "status"
        switch action {
        case "status":
            guard let tool = await YtDlp.resolve(managedIn: workspace.toolsDirectory) else {
                if config.json {
                    printJSON(["installed": false] as [String: Any])
                } else {
                    print("yt-dlp is not installed")
                }
                return
            }
            if config.json {
                printJSON(
                    [
                        "installed": true, "version": tool.version ?? "",
                        "path": tool.url.path, "origin": tool.origin.rawValue,
                        "stale": tool.isStale(),
                    ] as [String: Any])
            } else {
                let age = tool.isStale() ? "\tolder than \(YtDlp.staleAfterDays) days" : ""
                print("\(tool.version ?? "unknown")\t\(tool.origin.rawValue)\t\(tool.url.path)\(age)")
            }
        case "install":
            let installed = try await YtDlp.install(into: workspace.toolsDirectory)
            if config.json {
                printJSON(
                    ["version": installed.version ?? "", "path": installed.url.path]
                        as [String: Any])
            } else {
                print("yt-dlp \(installed.version ?? "") installed at \(installed.url.path)")
            }
        case "remove":
            try YtDlp.removeManaged(in: workspace.toolsDirectory)
            print("yt-dlp removed")
        default:
            throw CLIError.usage("unknown action: \(action)")
        }
    }

    static func enhance(
        _ arguments: [String], _ config: Configuration, _ store: LibraryStore,
        _ workspace: Workspace
    ) throws {
        let id = try requireRecording(arguments, store)
        guard var recording = try store.recording(id: id), let path = recording.normalizedAudioPath
        else { throw CLIError.usage("no normalized audio for this recording") }

        let options = AudioEnhancement.Options(
            normalizeLoudness: config.normalizeLoudness || !config.reduceNoise,
            reduceNoise: config.reduceNoise)
        let source = URL(fileURLWithPath: path)
        let destination = source.deletingLastPathComponent()
            .appendingPathComponent("audio-16k-traite.wav")
        guard
            let produced = try AudioEnhancement.process(
                audioURL: source, destination: destination, options: options)
        else { throw CLIError.usage("no processing requested") }

        recording.normalizedAudioPath = produced.path
        try store.update(recording)
        print(produced.path)
    }

    static func chapters(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        throws
    {
        let id = try requireRecording(arguments, store)
        let chapters = try store.generateChapters(recordingId: id)
        if config.json {
            printJSON(
                chapters.map {
                    ["start": $0.start, "end": $0.end ?? 0, "title": $0.text] as [String: Any]
                })
            return
        }
        for chapter in chapters {
            print("\(TranscriptExporter.timecode(chapter.start, includeMilliseconds: false))\t\(chapter.text)")
        }
    }

    static func semantic(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        throws
    {
        let index = SemanticIndex(store: store)
        let action = arguments.first ?? "search"
        switch action {
        case "index":
            if arguments.count > 1 {
                let id = try requireRecording(Array(arguments.dropFirst()), store)
                let count = try index.index(recordingId: id)
                print("\(count) segments indexed")
            } else {
                var total = 0
                for recording in try store.allRecordings() where recording.status == .done {
                    guard let id = recording.id else { continue }
                    total += (try? index.index(recordingId: id)) ?? 0
                }
                print("\(total) segments indexed")
            }
        case "search":
            let query = arguments.dropFirst().joined(separator: " ")
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            // Une requête trop courte rendait une liste vide, comme une recherche sans
            // résultat : le script ne pouvait pas distinguer l'erreur de l'absence.
            guard !trimmed.isEmpty else { throw CLIError.usage("specify a query") }
            guard trimmed.count >= 3 else {
                throw CLIError.usage("the query must contain at least 3 characters")
            }
            let results = try index.search(query, language: config.language)
            if config.json {
                printJSON(
                    results.map {
                        [
                            "recording_id": $0.recordingId, "recording": $0.recordingTitle,
                            "speaker": $0.speakerName ?? "", "start": $0.start, "text": $0.text,
                            "similarity": $0.similarity,
                        ] as [String: Any]
                    })
                return
            }
            for result in results {
                print(
                    String(
                        format: "%.2f\t%@\t%@\t%@", result.similarity, result.recordingTitle,
                        TranscriptExporter.timecode(result.start, includeMilliseconds: false),
                        result.text))
            }
        default:
            throw CLIError.usage("unknown action: \(action)")
        }
    }

    /// Un modèle qui ne connaît pas la langue imposée en ferait des mots d'une autre langue,
    /// sans erreur : le modèle léger rendait ainsi de l'anglais phonétique pour du français.
    static func requireLanguageSupport(modelId: String, language: String?) throws {
        if case .unsupported = ModelCatalog.advice(forModel: modelId, language: language) {
            throw CLIError.usage(
                "\(modelId) does not transcribe the language \(language ?? ""): choose "
                    + "another model with --model, or another language with --language")
        }
    }

    static func compare(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        async throws
    {
        let id = try requireRecording(arguments, store)
        guard let other = config.compareWith else {
            throw CLIError.usage("specify the second model with --with")
        }
        for modelId in [config.asrModelId, other] {
            try requireLanguageSupport(modelId: modelId, language: config.language)
        }
        let result = try await ModelComparison(store: store).compare(
            recordingId: id, modelIds: (config.asrModelId, other), language: config.language,
            computeUnits: config.computeUnits)

        if config.json {
            printJSON([
                "agreement": result.agreement,
                "left": [
                    "model": result.left.modelId, "words": result.left.wordCount,
                    "seconds": result.left.processingSeconds, "text": result.left.text,
                ],
                "right": [
                    "model": result.right.modelId, "words": result.right.wordCount,
                    "seconds": result.right.processingSeconds, "text": result.right.text,
                ],
            ] as [String: Any])
            return
        }
        print(String(format: "Agreement: %.1f %%", result.agreement * 100))
        for side in [result.left, result.right] {
            print(
                String(
                    format: "\n- %@ (%d words, %.1f s, confidence %.2f)\n%@", side.modelName,
                    side.wordCount, side.processingSeconds, side.averageConfidence, side.text))
        }
    }

    static func summarize(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        async throws
    {
        let document = try requireDocument(arguments, store)
        let summary = try await LocalIntelligence().summarize(document)
        // Le résumé est écrit en base comme le fait l'application : sans cela, la ligne de
        // commande et l'interface ne montrent plus le même document, et l'export ne porte
        // pas le résumé qui vient d'être calculé.
        if let id = document.recording.id {
            _ = try? store.saveSummary(recordingId: id, text: summary)
        }
        config.json ? printJSON(["summary": summary]) : print(summary)
    }

    /// Every network connection the app can open, and what turns it off.
    static func network(_ config: Configuration) {
        if config.json {
            printJSON(
                NetworkDisclosure.all.map {
                    ["key": $0.key, "hosts": $0.hosts, "trigger": $0.trigger, "setting": $0.setting]
                })
            return
        }
        for surface in NetworkDisclosure.all {
            print("\(surface.key)\t\(surface.hosts.joined(separator: ", "))")
            print("  when: \(surface.trigger)")
            print("  off:  \(surface.setting)")
        }
    }

    /// Free-form notes attached to a recording. Prints them when no change is asked for.
    static func notes(_ arguments: [String], _ config: Configuration, _ store: LibraryStore) throws
    {
        guard let first = arguments.first, let id = Int64(first) else {
            throw TranscriberError.invalidOperation("usage: transcriber notes <id> [--set <text>|--clear]")
        }
        guard let recording = try store.recording(id: id) else {
            throw TranscriberError.notFound("recording \(id)")
        }
        if config.clearNotes {
            try store.updateNotes(recordingId: id, notes: nil)
        } else if let text = config.noteText {
            try store.updateNotes(recordingId: id, notes: text)
        }
        let current = config.clearNotes ? nil : (config.noteText ?? recording.notes)
        if config.json {
            printJSON(["id": id, "notes": current ?? ""] as [String: Any])
        } else if let current, !current.isEmpty {
            print(current)
        }
    }

    /// Speaker names inferred from what is said. Prints the proposals, and writes them only
    /// when `--apply` is given: a small on-device model gets names wrong, and a command that
    /// silently rewrote the library would be worse than no command.
    static func identify(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        async throws
    {
        let document = try requireDocument(arguments, store)
        let candidates = (config.candidates ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let proposals = try await LocalIntelligence().identifySpeakerNames(
            document, candidates: candidates)
        // Le nom affiché du locuteur, celui que l'utilisateur voit partout ailleurs, et non
        // l'étiquette SPEAKER_0x construite pour l'invite du modèle.
        func currentName(_ proposal: SpeakerNameInference.Proposal) -> String {
            document.speaker(id: proposal.speakerId)?.resolvedName ?? proposal.label
        }

        if config.applyNames, !proposals.isEmpty {
            var names: [Int64: String] = [:]
            for proposal in proposals { names[proposal.speakerId] = proposal.name }
            _ = try SpeakerOperations(store: store, errorAudience: .machine).renameSpeakers(names)
        }

        if config.json {
            printJSON([
                "applied": config.applyNames,
                "speakers": proposals.map {
                    [
                        "speakerId": $0.speakerId, "label": $0.label,
                        "currentName": currentName($0), "name": $0.name,
                    ]
                },
            ] as [String: Any])
            return
        }
        if proposals.isEmpty {
            print("No speaker name could be read from the transcript.")
            return
        }
        for proposal in proposals { print("\(currentName(proposal))\t\(proposal.name)") }
        if !config.applyNames { print("\nRun again with --apply to write these names.") }
    }

    static func digest(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        async throws
    {
        let document = try requireDocument(arguments, store)
        let digest = try await LocalIntelligence().digest(document)
        if config.json {
            printJSON([
                "summary": digest.summary, "decisions": digest.decisions,
                "actions": digest.actions, "questions": digest.questions,
            ] as [String: Any])
            return
        }
        // Les intitulés reprennent les marqueurs de `IntelligencePrompts` : la ligne de
        // commande n'est pas traduite et ne doit pas réétiqueter en français un compte rendu
        // rédigé dans la langue de la transcription.
        print("\(IntelligencePrompts.summaryMarker)\n\(digest.summary)")
        for (title, items) in [
            (IntelligencePrompts.decisionsMarker, digest.decisions),
            (IntelligencePrompts.actionsMarker, digest.actions),
            (IntelligencePrompts.questionsMarker, digest.questions),
        ] where !items.isEmpty {
            print("\n\(title)")
            for item in items { print("- \(item)") }
        }
    }

    static func folders(_ config: Configuration, _ store: LibraryStore) throws {
        let tree = try store.folderTree()
        // L'option promise par l'aide était ignorée : un script recevait l'arbre en texte, et
        // rien du tout sur une bibliothèque sans dossier.
        if config.json {
            func object(_ node: FolderNode) -> [String: Any] {
                [
                    "id": node.id, "name": node.name, "recordingCount": node.recordingCount,
                    "children": node.children.map(object),
                ]
            }
            printJSON(tree.map(object))
            return
        }
        func walk(_ nodes: [FolderNode], depth: Int) {
            for node in nodes {
                print(
                    String(repeating: "  ", count: depth)
                        + "\(node.id)\t\(node.name)\t\(node.recordingCount)")
                walk(node.children, depth: depth + 1)
            }
        }
        walk(tree, depth: 0)
    }

    static func tags(_ config: Configuration, _ store: LibraryStore) throws {
        let usage = try store.tagUsage()
        if config.json {
            printJSON(
                usage.map { ["id": $0.tag.id ?? 0, "name": $0.tag.name, "count": $0.count] })
            return
        }
        for entry in usage { print("\(entry.tag.id ?? 0)\t\(entry.tag.name)\t\(entry.count)") }
    }

    static func purge(_ config: Configuration, _ store: LibraryStore, _ workspace: Workspace) throws {
        guard let days = config.olderThanDays else {
            throw CLIError.usage("specify --older-than <days>")
        }
        let count = try store.purgeAudio(olderThan: days, workspace: workspace)
        print("\(count) audio file(s) deleted, transcripts kept")
    }

    /// Identifiant d'un enregistrement qui existe. Un identifiant inconnu rendait une sortie
    /// vide et un code de succès : un script ne distinguait pas « aucun résultat » de
    /// « mauvais identifiant ».
    static func requireRecording(_ arguments: [String], _ store: LibraryStore) throws -> Int64 {
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
        guard try store.recording(id: id) != nil else {
            throw CLIError.usage("recording not found: \(id)")
        }
        return id
    }

    static func requireDocument(_ arguments: [String], _ store: LibraryStore) throws
        -> TranscriptDocument
    {
        let id = try requireRecording(arguments, store)
        guard let document = try store.loadDocument(recordingId: id) else {
            throw CLIError.usage("recording not found: \(id)")
        }
        return document
    }

    /// Taille lisible, en anglais neutre.
    ///
    /// `ByteCountFormatter` suivrait la langue du système et ferait parler la ligne de
    /// commande en français sur une machine française : elle reste en anglais par principe.
    static func fileSize(_ bytes: Int64) -> String {
        let units = ["bytes", "kB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        return index == 0
            ? String(format: "%.0f %@", value, units[index])
            : String(format: "%.1f %@", value, units[index])
    }

    static func jsonObject(for document: TranscriptDocument) throws -> [String: Any] {
        let data = try TranscriptExporter.render(document, format: .json)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

/// Affiche la progression sur la sortie d'erreur pour ne pas polluer un chaînage.
final class ProgressReporter: @unchecked Sendable {
    private let quiet: Bool
    private var lastStep: String = ""
    private let lock = NSLock()

    init(quiet: Bool) { self.quiet = quiet }

    func report(_ progress: PipelineProgress) {
        guard !quiet else { return }
        lock.lock()
        defer { lock.unlock() }
        let label: String
        switch progress.step {
        case .preparing: label = "preparing"
        case .extracting: label = "extracting audio"
        case .diarizing: label = "diarizing"
        case .transcribing: label = "transcribing"
        case .merging: label = "merging"
        case .finishing: label = "finishing"
        }
        let line = String(format: "  %@ %3.0f %%", label.padding(toLength: 18, withPad: " ", startingAt: 0), progress.overall * 100)
        FileHandle.standardError.write(Data("\r\(line)".utf8))
        lastStep = label
    }

    func finish() {
        guard !quiet else { return }
        FileHandle.standardError.write(Data("\n".utf8))
    }
}
