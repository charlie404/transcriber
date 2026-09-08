import CoreML
import Foundation
import TranscriberCore

// Interface en ligne de commande (AUT-01, AUT-02) : les mêmes capacités que l'application,
// avec une sortie JSON pour le chaînage.

// MARK: - Résolution de la configuration (SET-04)
//
// Ordre : option de ligne de commande, puis variable d'environnement, puis fichier de
// configuration, puis valeur par défaut.

struct Configuration: Sendable {
    var workspacePath: String?
    var asrModelId: String = "parakeet-tdt-0.6b-v3"
    var language: String?
    var speakers: Int?
    var clusteringThreshold: Double = 0.6
    var minDurationOn: Double = 0.2
    var minDurationOff: Double = 0.5
    var removeFillers = false
    var removeSilences = false
    var identifySpeakers = true
    /// Ressemblance minimale pour rattacher un locuteur à une personne connue.
    var voiceThreshold: Double?
    /// `identify` : écrire les noms proposés, au lieu de seulement les afficher.
    var applyNames = false
    /// `notes` : texte à écrire, et effacement explicite.
    var noteText: String?
    var clearNotes = false
    /// `identify` : liste de participants qui fait autorité sur les noms acceptés.
    var candidates: String?
    var format: ExportFormat = .txt
    var output: String?
    var json = false
    var quiet = false
    var normalizeLoudness = false
    var reduceNoise = false
    var computeUnitsName: String?
    var templateId: String?
    var compareWith: String?
    var olderThanDays: Int?
    var recordSources = "micro"
    var recordSeconds: Double?
    var skipLanguageRepair = false
    var repairFragmentSeconds: Double?
    var repairThreshold: Double?
    var offline = false

    /// Valeurs acceptées par `--compute-units`. Une valeur inconnue doit être refusée :
    /// `computeUnits` la traduirait en `nil`, c'est-à-dire en « laisse le moteur choisir »,
    /// et la faute de frappe passerait pour un réglage appliqué.
    static let computeUnitNames = ["cpu", "ane", "neural", "gpu", "all"]

    var computeUnits: MLComputeUnits? {
        switch computeUnitsName {
        case "cpu": return .cpuOnly
        case "ane", "neural": return .cpuAndNeuralEngine
        case "gpu": return .cpuAndGPU
        case "all": return .all
        default: return nil
        }
    }

    static func resolve(arguments: [String]) throws -> (Configuration, [String]) {
        var config = Configuration()

        // 3 · Fichier de configuration
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/transcriber/config.json")
        if let data = try? Data(contentsOf: configURL),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            config.apply(dictionary: object)
        }

        // 2 · Variables d'environnement
        let environment = ProcessInfo.processInfo.environment
        if let value = environment["TRANSCRIBER_WORKSPACE"] { config.workspacePath = value }
        if let value = environment["TRANSCRIBER_MODEL"] { config.asrModelId = value }
        if let value = environment["TRANSCRIBER_LANGUAGE"] { config.language = value }
        if let value = environment["TRANSCRIBER_THRESHOLD"], let number = Double(value) {
            config.clusteringThreshold = number
        }
        if let value = environment["TRANSCRIBER_SPEAKERS"], let number = Int(value) {
            config.speakers = number
        }
        if let value = environment["TRANSCRIBER_VOICE_THRESHOLD"], let number = Double(value),
            (0...1).contains(number)
        {
            config.voiceThreshold = number
        }

        // 1 · Options de ligne de commande
        var positional: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func next() throws -> String {
                index += 1
                guard index < arguments.count else {
                    throw CLIError.usage("missing value after \(argument)")
                }
                return arguments[index]
            }
            // Une valeur mal formée doit arrêter la commande. Retomber sur la valeur par
            // défaut ferait travailler un script sur des réglages qu'il n'a pas demandés,
            // sans le moindre signe, et une valeur hors domaine piège plus loin dans le
            // programme, une fois le travail commencé.
            func number(min: Double? = nil, max: Double? = nil) throws -> Double {
                let raw = try next()
                // `Double("inf")` s'analyse sans erreur et piège ensuite exactement comme
                // une valeur négative à la conversion en entier non signé.
                guard let value = Double(raw), value.isFinite else {
                    throw CLIError.usage("\(argument) expects a number, got: \(raw)")
                }
                if let min, value < min { throw CLIError.usage("\(argument) must be >= \(min)") }
                if let max, value > max { throw CLIError.usage("\(argument) must be <= \(max)") }
                return value
            }
            func integer(min: Int) throws -> Int {
                let raw = try next()
                guard let value = Int(raw) else {
                    throw CLIError.usage("\(argument) expects an integer, got: \(raw)")
                }
                guard value >= min else { throw CLIError.usage("\(argument) must be >= \(min)") }
                return value
            }
            switch argument {
            case "--workspace": config.workspacePath = try next()
            case "--model": config.asrModelId = try next()
            case "--language": config.language = try next()
            case "--speakers": config.speakers = try integer(min: 1)
            case "--threshold": config.clusteringThreshold = try number(min: 0, max: 1)
            case "--voice-threshold": config.voiceThreshold = try number(min: 0, max: 1)
            case "--min-duration-on": config.minDurationOn = try number(min: 0)
            case "--min-duration-off": config.minDurationOff = try number(min: 0)
            case "--format":
                let raw = try next()
                guard let format = ExportFormat(rawValue: raw) else {
                    throw CLIError.usage("unknown format: \(raw)")
                }
                config.format = format
            case "--output", "-o": config.output = try next()
            case "--remove-fillers": config.removeFillers = true
            case "--skip-silence": config.removeSilences = true
            case "--no-language-repair": config.skipLanguageRepair = true
            case "--repair-fragment": config.repairFragmentSeconds = try number(min: 0)
            case "--repair-threshold": config.repairThreshold = try number(min: 0, max: 1)
            case "--normalize": config.normalizeLoudness = true
            case "--denoise": config.reduceNoise = true
            case "--compute-units":
                let raw = try next()
                guard Self.computeUnitNames.contains(raw) else {
                    throw CLIError.usage("unknown compute units: \(raw)")
                }
                config.computeUnitsName = raw
            case "--template": config.templateId = try next()
            case "--with": config.compareWith = try next()
            case "--older-than": config.olderThanDays = try integer(min: 1)
            case "--sources": config.recordSources = try next()
            case "--seconds": config.recordSeconds = try number(min: 0.001)
            case "--no-voice-library": config.identifySpeakers = false
            case "--apply": config.applyNames = true
            case "--set": config.noteText = try next()
            case "--clear": config.clearNotes = true
            case "--candidates": config.candidates = try next()
            case "--offline": config.offline = true
            case "--json": config.json = true
            case "--quiet", "-q": config.quiet = true
            default:
                if argument.hasPrefix("-") {
                    throw CLIError.usage("unknown option: \(argument)")
                }
                positional.append(argument)
            }
            index += 1
        }
        return (config, positional)
    }

    mutating func apply(dictionary: [String: Any]) {
        if let value = dictionary["workspace"] as? String { workspacePath = value }
        if let value = dictionary["model"] as? String { asrModelId = value }
        if let value = dictionary["language"] as? String { language = value }
        if let value = dictionary["speakers"] as? Int { speakers = value }
        if let value = dictionary["clusteringThreshold"] as? Double { clusteringThreshold = value }
        if let value = dictionary["removeFillers"] as? Bool { removeFillers = value }
        if let value = dictionary["removeSilences"] as? Bool { removeSilences = value }
        if let value = dictionary["identifySpeakers"] as? Bool { identifySpeakers = value }
    }

    var workspace: Workspace {
        workspacePath.map { Workspace(root: URL(fileURLWithPath: $0)) } ?? .default()
    }

    var processingOptions: ProcessingOptions {
        ProcessingOptions(
            asrModelId: asrModelId,
            diarization: DiarizationOptions(
                numberOfSpeakers: speakers,
                clusteringThreshold: clusteringThreshold,
                minDurationOn: minDurationOn,
                minDurationOff: minDurationOff),
            postProcessing: TextPostProcessor.Options(removeFillers: removeFillers),
            identifySpeakers: identifySpeakers,
            voiceSimilarityThreshold: Float(voiceThreshold ?? 0.6),
            removeSilences: removeSilences,
            language: language,
            languageRepair: {
                // On part des valeurs par défaut de la bibliothèque et on ne remplace que
                // ce que la ligne de commande a explicitement demandé.
                var options = LanguageRepair.Options()
                options.isEnabled = !skipLanguageRepair
                if let seconds = repairFragmentSeconds { options.maximumSegmentDuration = seconds }
                if let threshold = repairThreshold { options.foreignShareThreshold = threshold }
                return options
            }())
    }
}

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

func printJSON(_ object: Any) {
    guard let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else { return }
    print(String(decoding: data, as: UTF8.self))
}

let usage = """
    transcriber: local transcription and diarization

    USAGE
      transcriber transcribe <file|folder>...      Transcribe and diarize
      transcriber list                             List the library
      transcriber search <query>                   Full-text search
      transcriber export <id>                      Export a transcript
      transcriber models [install|remove] [id]     Manage models
      transcriber speakers <id>                    Per-speaker statistics
      transcriber record <output>                  Record microphone and/or system audio
      transcriber download <address>               Fetch the audio of an address (yt-dlp)
      transcriber downloader [install|remove]      Install or remove the yt-dlp binary
      transcriber enhance <id>                     Level the loudness, reduce the noise
      transcriber chapters <id>                    Split into chapters
      transcriber semantic index|search <arg>      Search by meaning
      transcriber compare <id> --with <model>      Compare two models on the same audio
      transcriber summarize <id>                   Summary from the local model
      transcriber digest <id>                      Decisions, actions and questions
      transcriber identify <id> [--apply]          Speaker names read from the transcript
      transcriber notes <id> [--set <text>|--clear]  Free-form notes attached to a recording

      transcriber network                          List every connection the app can open

    Voice library:
      --voice-threshold <0-1>                      Minimum similarity to reuse a known person
      transcriber folders | tags                   Organization
      transcriber purge --older-than <days>        Delete old audio files
      transcriber mcp                              MCP server on standard input/output

    OPTIONS
      --workspace <path>        Library location
      --model <id>              Transcription model
      --language <code>         Force the language (fr, en, de…)
      --speakers <n>            Expected number of speakers
      --threshold <0-1>         Voice clustering threshold
      --min-duration-on <s>     Minimum speech turn
      --min-duration-off <s>    Silence bridged inside a turn
      --format <txt|markdown|json|srt|vtt|csv|tsv|rttm|docx|pdf|fcpxml|premiereMarkers>
      --output, -o <path>       Output file
      --remove-fillers          Remove the filler words
      --skip-silence            Skip the silences (faster transcription)
      --no-language-repair      Do not retry the passages that drifted
      --normalize               Level the loudness before transcription
      --denoise                 Reduce the background noise before transcription
      --compute-units <cpu|ane|gpu|all>   Choose the inference hardware
      --template <id>           Custom export template
      --with <model>            Second model for the comparison
      --sources <mic|system|both>   Recording sources
      --seconds <n>             Recording duration
      --no-voice-library        Do not match the known voices
      --offline                 Never download a model; fail if one is missing
      --json                    JSON output for chaining
      --quiet, -q               No progress

    Resolution order: option, environment variable (TRANSCRIBER_*),
    ~/.config/transcriber/config.json, default value.
    """

// MARK: - Exécution

@main
struct CLI {
    static func main() async {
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

        do {
            let (config, positional) = try Configuration.resolve(arguments: arguments)
            // Le verrou doit être posé avant que le moindre chargeur FluidAudio ne soit
            // touché : au-delà, un modèle absent serait déjà parti en téléchargement.
            ModelCatalog.setDownloadsAllowed(!config.offline)
            let workspace = config.workspace
            try workspace.prepare()
            let database = try AppDatabase.open(at: workspace.databaseURL)
            let store = LibraryStore(database: database)

            switch command {
            case "transcribe": try await transcribe(positional, config, store, workspace)
            case "list": try list(config, store)
            case "search": try search(positional, config, store)
            case "export": try export(positional, config, store)
            case "speakers": try speakers(positional, config, store)
            case "models": try await models(positional, config)
            case "record": try await record(positional, config, store, workspace)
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
            case "network": network(config)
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
            printError(error.localizedDescription)
            exit(1)
        }
    }

    // MARK: Commandes

    static func transcribe(
        _ paths: [String], _ config: Configuration, _ store: LibraryStore, _ workspace: Workspace
    ) async throws {
        guard !paths.isEmpty else { throw CLIError.usage("specify at least one file") }
        let urls = paths.map { URL(fileURLWithPath: $0) }

        let importer = MediaImporter(store: store, workspace: workspace)
        let result = await importer.import(urls)
        for rejection in result.rejected {
            printError("\(rejection.url.lastPathComponent): \(rejection.reason)")
        }

        var toProcess = result.imported
        toProcess.append(contentsOf: result.duplicates)
        guard !toProcess.isEmpty else { throw CLIError.usage("no usable file") }

        let pipeline = TranscriptionPipeline(
            store: store,
            workspace: workspace,
            transcriptionEngine: ParakeetEngine(
                modelId: config.asrModelId, computeUnits: config.computeUnits),
            diarizationEngine: FluidDiarizationEngine(computeUnits: config.computeUnits))

        var outputs: [[String: Any]] = []
        for recording in toProcess {
            guard let id = recording.id else { continue }
            if !config.quiet {
                FileHandle.standardError.write(Data("→ \(recording.title)\n".utf8))
            }
            var options = config.processingOptions
            options.resume = true

            let reporter = ProgressReporter(quiet: config.quiet)
            try await pipeline.process(
                recordingId: id, options: options,
                progress: { progress in reporter.report(progress) })
            reporter.finish()

            guard let document = try store.loadDocument(recordingId: id) else { continue }
            if config.json {
                outputs.append(try jsonObject(for: document))
            } else if let output = config.output {
                let url = URL(fileURLWithPath: output)
                let destination =
                    toProcess.count > 1
                    ? url.appendingPathComponent(
                        TranscriptExporter.suggestedFileName(for: document, format: config.format))
                    : url
                try TranscriptExporter.write(document, format: config.format, to: destination)
                if !config.quiet { print(destination.path) }
            } else {
                let data = try TranscriptExporter.render(document, format: config.format)
                print(String(decoding: data, as: UTF8.self))
            }
        }
        if config.json { printJSON(outputs.count == 1 ? outputs[0] : outputs) }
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
        guard !query.isEmpty else { throw CLIError.usage("specify a query") }
        let hits = try store.search(query)
        if config.json {
            printJSON(
                hits.map { hit in
                    [
                        "recordingId": hit.recordingId,
                        "recording": hit.recordingTitle,
                        "speaker": hit.speakerName ?? "",
                        "start": hit.start,
                        "text": hit.snippet.replacingOccurrences(of: "⟦", with: "")
                            .replacingOccurrences(of: "⟧", with: ""),
                    ] as [String: Any]
                })
            return
        }
        for hit in hits {
            let time = TranscriptExporter.timecode(hit.start, includeMilliseconds: false)
            print("\(hit.recordingTitle)\t\(time)\t\(hit.speakerName ?? "-")\t\(hit.snippet)")
        }
    }

    static func export(_ arguments: [String], _ config: Configuration, _ store: LibraryStore) throws {
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
        guard let document = try store.loadDocument(recordingId: id) else {
            throw CLIError.usage("recording not found: \(id)")
        }
        if let templateId = config.templateId {
            guard let template = TemplateExporter.builtins.first(where: { $0.id == templateId })
            else { throw CLIError.usage("unknown template: \(templateId)") }
            let text = TemplateExporter.render(template, document: document)
            if let output = config.output {
                try Data(text.utf8).write(to: URL(fileURLWithPath: output), options: .atomic)
            } else {
                print(text)
            }
            return
        }
        let data = try TranscriptExporter.render(document, format: config.format)
        if let output = config.output {
            try data.write(to: URL(fileURLWithPath: output), options: .atomic)
        } else if config.format.isBinary {
            throw CLIError.usage("this format requires a file output (--output)")
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    static func speakers(_ arguments: [String], _ config: Configuration, _ store: LibraryStore) throws {
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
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
                    "\(state.isInstalled ? "✓" : "·") \(state.descriptor.name)\t\(state.isInstalled ? size : "\(state.descriptor.approximateSizeMB) MB to download")"
                )
            }
        case "install", "remove":
            guard let id = arguments.dropFirst().first,
                let descriptor = ModelCatalog.descriptors.first(where: { $0.id == id })
            else { throw CLIError.usage("specify the model identifier") }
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
        let sources: CaptureSources
        // Les valeurs canoniques sont anglaises. Les anciennes valeurs françaises restent
        // acceptées comme alias, pour ne pas casser les scripts déjà écrits.
        switch config.recordSources {
        case "system", "systeme": sources = .systemOnly
        case "both", "les-deux": sources = .both
        default: sources = .microphoneOnly
        }
        let destination = arguments.first.map { URL(fileURLWithPath: $0) }
            ?? workspace.recordingsDirectory.appendingPathComponent(defaultRecordingFileName())

        // Sans terminal pour l'arrêter, une session lancée sans `--seconds` serait
        // interrompue aussitôt par un `readLine()` qui rend nil. Le contrôle précède le
        // démarrage de la capture : sinon un fichier quasi vide entrerait en bibliothèque
        // et le script croirait avoir enregistré.
        guard config.recordSeconds != nil || isatty(FileHandle.standardInput.fileDescriptor) == 1
        else {
            throw CLIError.usage("--seconds is required when standard input is not a terminal")
        }

        let session = RecordingSession(destination: destination, sources: sources)
        try await session.start()
        FileHandle.standardError.write(
            Data("Recording to \(destination.lastPathComponent)…\n".utf8))

        if let seconds = config.recordSeconds {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        } else {
            FileHandle.standardError.write(Data("Press Return to stop.\n".utf8))
            _ = readLine()
        }
        let result = try await session.stop()

        var recording = Recording(
            sourcePath: result.url.path,
            title: result.url.deletingPathExtension().lastPathComponent,
            duration: result.duration, mediaKind: .audio, fileFormat: "wav",
            channelMode: result.isChannelSeparated ? .separatedSources : .mixed)
        recording = try store.insert(recording)
        if config.json {
            printJSON([
                "id": recording.id ?? 0, "path": result.url.path, "duration": result.duration,
                "channelSeparated": result.isChannelSeparated,
            ] as [String: Any])
        } else {
            print(result.url.path)
        }
    }

    /// Nom de fichier par défaut d'un enregistrement lancé depuis la ligne de commande.
    ///
    /// Horodatage figé comme dans l'application : locale POSIX et calendrier grégorien pour
    /// qu'aucun réglage de l'utilisateur ne réinterprète le format, date en forme ISO et
    /// heure séparée par des points pour que les noms se classent chronologiquement par
    /// simple tri de texte, sans caractère interdit dans un nom de fichier. Les secondes
    /// évitent qu'un script enchaînant deux enregistrements dans la même minute écrase le
    /// premier fichier. Le libellé reste en anglais : la ligne de commande n'est pas traduite.
    static func defaultRecordingFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Recording \(formatter.string(from: date)).wav"
    }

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
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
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
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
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
            if let value = arguments.dropFirst().first, let id = Int64(value) {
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

    static func compare(_ arguments: [String], _ config: Configuration, _ store: LibraryStore)
        async throws
    {
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
        guard let other = config.compareWith else {
            throw CLIError.usage("specify the second model with --with")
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
            try? store.saveSummary(recordingId: id, text: summary)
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

        if config.applyNames, !proposals.isEmpty {
            var names: [Int64: String] = [:]
            for proposal in proposals { names[proposal.speakerId] = proposal.name }
            _ = try SpeakerOperations(store: store, errorAudience: .machine).renameSpeakers(names)
        }

        if config.json {
            printJSON([
                "applied": config.applyNames,
                "speakers": proposals.map {
                    ["speakerId": $0.speakerId, "label": $0.label, "name": $0.name]
                },
            ] as [String: Any])
            return
        }
        if proposals.isEmpty {
            print("No speaker name could be read from the transcript.")
            return
        }
        for proposal in proposals { print("\(proposal.label)\t\(proposal.name)") }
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
        func walk(_ nodes: [FolderNode], depth: Int) {
            for node in nodes {
                print(
                    String(repeating: "  ", count: depth)
                        + "\(node.id)\t\(node.name)\t\(node.recordingCount)")
                walk(node.children, depth: depth + 1)
            }
        }
        walk(try store.folderTree(), depth: 0)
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

    static func requireDocument(_ arguments: [String], _ store: LibraryStore) throws
        -> TranscriptDocument
    {
        guard let first = arguments.first, let id = Int64(first) else {
            throw CLIError.usage("specify the recording identifier")
        }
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
