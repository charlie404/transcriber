import CoreML
import Foundation

/// Erreur d'utilisation de la ligne de commande. Le message reste en anglais : `transcriber`
/// est une surface pour programmes, elle ne change pas avec la langue de l'utilisateur.
public struct CommandLineError: LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Réglages d'une commande `transcriber` (SET-04).
///
/// Ordre de résolution : option de ligne de commande, puis variable d'environnement, puis
/// fichier de configuration, puis valeur par défaut. Une valeur mal formée arrête la
/// commande, d'où qu'elle vienne. Retomber sur la valeur par défaut ferait travailler un
/// script sur des réglages qu'il n'a pas demandés, sans le moindre signe : seules les
/// options étaient contrôlées, si bien que `TRANSCRIBER_THRESHOLD=0,7` ou une clé mal
/// orthographiée dans le fichier passaient en silence.
public struct CommandLineConfiguration: Sendable {
    public var workspacePath: String?
    public var asrModelId: String = "parakeet-tdt-0.6b-v3"
    public var language: String?
    public var speakers: Int?
    // Les valeurs par défaut de la diarisation sont celles du traitement : la ligne de
    // commande gardait en dur un tour minimal de 0,2 s quand l'application passait à 0,5 s,
    // valeur mesurée meilleure sur des réunions (voir `DiarizationOptions`).
    public var clusteringThreshold: Double = DiarizationOptions.default.clusteringThreshold
    public var minDurationOn: Double = DiarizationOptions.default.minDurationOn
    public var minDurationOff: Double = DiarizationOptions.default.minDurationOff
    public var removeFillers = false
    public var removeSilences = false
    public var identifySpeakers = true
    /// Ressemblance minimale pour rattacher un locuteur à une personne connue.
    public var voiceThreshold: Double?
    /// `identify` : écrire les noms proposés, au lieu de seulement les afficher.
    public var applyNames = false
    /// `notes` : texte à écrire, et effacement explicite.
    public var noteText: String?
    public var clearNotes = false
    /// `identify` : liste de participants qui fait autorité sur les noms acceptés.
    public var candidates: String?
    public var format: ExportFormat = .txt
    public var output: String?
    public var json = false
    public var quiet = false
    public var normalizeLoudness = false
    public var reduceNoise = false
    public var computeUnitsName: String?
    /// `export --template` : identifiant, nom ou fichier de gabarit.
    public var templateReference: String?
    public var compareWith: String?
    public var olderThanDays: Int?
    public var recordSources: CaptureSources = .microphoneOnly
    public var recordSeconds: Double?
    public var skipLanguageRepair = false
    public var repairFragmentSeconds: Double?
    public var repairThreshold: Double?
    /// `transcribe` : retraiter un fichier déjà transcrit, corrections comprises.
    public var force = false
    /// Autorise le téléchargement d'un modèle manquant pendant la commande.
    ///
    /// Éteint par défaut : une transcription lançait sinon plusieurs centaines de Mo de
    /// téléchargement depuis huggingface.co, alors que la promesse du produit est qu'aucun
    /// téléchargement ne part sans demande explicite. `models install` reste la voie
    /// explicite, `--allow-downloads` l'autre.
    public var allowDownloads = false

    public init() {}

    // MARK: - Valeurs reconnues

    /// Valeurs acceptées par `--compute-units`. Une valeur inconnue doit être refusée :
    /// `computeUnits` la traduirait en `nil`, c'est-à-dire en « laisse le moteur choisir »,
    /// et la faute de frappe passerait pour un réglage appliqué.
    public static let computeUnitNames = ["cpu", "ane", "neural", "gpu", "all"]

    /// Variables d'environnement lues, pour l'aide.
    public static let environmentVariables = [
        "TRANSCRIBER_WORKSPACE", "TRANSCRIBER_MODEL", "TRANSCRIBER_LANGUAGE",
        "TRANSCRIBER_SPEAKERS", "TRANSCRIBER_THRESHOLD", "TRANSCRIBER_VOICE_THRESHOLD",
        "TRANSCRIBER_CONFIG",
    ]

    /// Clés du fichier de configuration, pour l'aide et le message d'une clé inconnue.
    public static let fileKeys = [
        "workspace", "model", "language", "speakers", "clusteringThreshold", "voiceThreshold",
        "removeFillers", "removeSilences", "identifySpeakers", "allowDownloads",
    ]

    /// Fichier lu quand `TRANSCRIBER_CONFIG` ne désigne pas d'autre fichier.
    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/transcriber/config.json")
    }

    /// Identifiants des modèles de transcription, ceux que l'application propose.
    public static var transcriptionModelIds: [String] {
        ModelCatalog.descriptors.filter { $0.role == .transcription }.map(\.id)
    }

    public var computeUnits: MLComputeUnits? {
        switch computeUnitsName {
        case "cpu": return .cpuOnly
        case "ane", "neural": return .cpuAndNeuralEngine
        case "gpu": return .cpuAndGPU
        case "all": return .all
        default: return nil
        }
    }

    // MARK: - Résolution

    public static func resolve(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (CommandLineConfiguration, [String]) {
        var config = CommandLineConfiguration()

        // 3 · Fichier de configuration. Absent, il ne compte pas ; présent, il doit être
        // juste. Un chemin donné explicitement doit, lui, exister.
        let explicitPath = environment["TRANSCRIBER_CONFIG"].flatMap { $0.isEmpty ? nil : $0 }
        let fileURL = explicitPath.map { URL(fileURLWithPath: $0) } ?? defaultFileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw CommandLineError("cannot read \(fileURL.path)")
            }
            try config.apply(file: data, path: fileURL.path)
        } else if explicitPath != nil {
            throw CommandLineError("TRANSCRIBER_CONFIG: no such file: \(fileURL.path)")
        }

        // 2 · Variables d'environnement
        try config.apply(environment: environment)

        // 1 · Options de ligne de commande
        var positional: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            func next() throws -> String {
                index += 1
                guard index < arguments.count else {
                    throw CommandLineError("missing value after \(argument)")
                }
                return arguments[index]
            }
            switch argument {
            case "--workspace": config.workspacePath = try next()
            case "--model":
                config.asrModelId = try transcriptionModel(try next(), source: argument)
            case "--language": config.language = try language(try next(), source: argument)
            case "--speakers": config.speakers = try integer(try next(), source: argument, minimum: 1)
            case "--threshold":
                config.clusteringThreshold = try number(
                    try next(), source: argument, minimum: 0, maximum: 1)
            case "--voice-threshold":
                config.voiceThreshold = try number(
                    try next(), source: argument, minimum: 0, maximum: 1)
            case "--min-duration-on":
                config.minDurationOn = try number(try next(), source: argument, minimum: 0)
            case "--min-duration-off":
                config.minDurationOff = try number(try next(), source: argument, minimum: 0)
            case "--format":
                let raw = try next()
                guard let format = ExportFormat(rawValue: raw) else {
                    throw CommandLineError(
                        "unknown format: \(raw) (expected one of: \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")))"
                    )
                }
                config.format = format
            case "--output", "-o": config.output = try next()
            case "--remove-fillers": config.removeFillers = true
            case "--skip-silence": config.removeSilences = true
            case "--no-language-repair": config.skipLanguageRepair = true
            case "--repair-fragment":
                config.repairFragmentSeconds = try number(try next(), source: argument, minimum: 0)
            case "--repair-threshold":
                config.repairThreshold = try number(
                    try next(), source: argument, minimum: 0, maximum: 1)
            case "--normalize": config.normalizeLoudness = true
            case "--denoise": config.reduceNoise = true
            case "--compute-units":
                let raw = try next()
                guard computeUnitNames.contains(raw) else {
                    throw CommandLineError("unknown compute units: \(raw)")
                }
                config.computeUnitsName = raw
            case "--template": config.templateReference = try next()
            case "--with": config.compareWith = try transcriptionModel(try next(), source: argument)
            case "--older-than":
                config.olderThanDays = try integer(try next(), source: argument, minimum: 1)
            case "--sources": config.recordSources = try captureSources(try next(), source: argument)
            case "--seconds":
                config.recordSeconds = try number(try next(), source: argument, minimum: 0.001)
            case "--no-voice-library": config.identifySpeakers = false
            case "--apply": config.applyNames = true
            case "--set": config.noteText = try next()
            case "--clear": config.clearNotes = true
            case "--candidates": config.candidates = try next()
            case "--force": config.force = true
            case "--allow-downloads": config.allowDownloads = true
            // Conservée pour les scripts écrits avant que le verrou ne devienne la règle.
            case "--offline": config.allowDownloads = false
            case "--json": config.json = true
            case "--quiet", "-q": config.quiet = true
            default:
                if argument.hasPrefix("-") {
                    throw CommandLineError("unknown option: \(argument)")
                }
                positional.append(argument)
            }
            index += 1
        }
        return (config, positional)
    }

    /// Variables d'environnement. Une variable vide compte comme absente : c'est ainsi
    /// qu'un script en neutralise une héritée.
    mutating func apply(environment: [String: String]) throws {
        func value(_ name: String) -> String? {
            guard let raw = environment[name], !raw.isEmpty else { return nil }
            return raw
        }
        if let raw = value("TRANSCRIBER_WORKSPACE") { workspacePath = raw }
        if let raw = value("TRANSCRIBER_MODEL") {
            asrModelId = try Self.transcriptionModel(raw, source: "TRANSCRIBER_MODEL")
        }
        if let raw = value("TRANSCRIBER_LANGUAGE") {
            language = try Self.language(raw, source: "TRANSCRIBER_LANGUAGE")
        }
        if let raw = value("TRANSCRIBER_THRESHOLD") {
            clusteringThreshold = try Self.number(
                raw, source: "TRANSCRIBER_THRESHOLD", minimum: 0, maximum: 1)
        }
        if let raw = value("TRANSCRIBER_SPEAKERS") {
            speakers = try Self.integer(raw, source: "TRANSCRIBER_SPEAKERS", minimum: 1)
        }
        if let raw = value("TRANSCRIBER_VOICE_THRESHOLD") {
            voiceThreshold = try Self.number(
                raw, source: "TRANSCRIBER_VOICE_THRESHOLD", minimum: 0, maximum: 1)
        }
    }

    /// Fichier de configuration : un objet JSON dont chaque clé est connue et chaque valeur
    /// du bon type, dans son domaine.
    mutating func apply(file data: Data, path: String) throws {
        guard let parsed = try? JSONSerialization.jsonObject(with: data),
            let object = parsed as? [String: Any]
        else {
            throw CommandLineError("\(path): a JSON object is expected")
        }
        func source(_ key: String) -> String { "\(path): \(key)" }
        func isBoolean(_ value: Any) -> Bool {
            (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        }
        func string(_ key: String, _ value: Any) throws -> String {
            guard let text = value as? String, !text.isEmpty else {
                throw CommandLineError("\(source(key)) must be a non-empty string")
            }
            return text
        }
        func boolean(_ key: String, _ value: Any) throws -> Bool {
            guard isBoolean(value), let flag = value as? Bool else {
                throw CommandLineError("\(source(key)) must be true or false")
            }
            return flag
        }
        func fraction(_ key: String, _ value: Any) throws -> Double {
            guard !isBoolean(value), let number = value as? Double else {
                throw CommandLineError("\(source(key)) must be a number between 0 and 1")
            }
            return try Self.number(String(number), source: source(key), minimum: 0, maximum: 1)
        }

        for (key, value) in object.sorted(by: { $0.key < $1.key }) {
            switch key {
            case "workspace": workspacePath = try string(key, value)
            case "model":
                asrModelId = try Self.transcriptionModel(try string(key, value), source: source(key))
            case "language":
                language = try Self.language(try string(key, value), source: source(key))
            case "speakers":
                guard !isBoolean(value), let count = value as? Int else {
                    throw CommandLineError("\(source(key)) must be a whole number")
                }
                speakers = try Self.integer(String(count), source: source(key), minimum: 1)
            case "clusteringThreshold": clusteringThreshold = try fraction(key, value)
            case "voiceThreshold": voiceThreshold = try fraction(key, value)
            case "removeFillers": removeFillers = try boolean(key, value)
            case "removeSilences": removeSilences = try boolean(key, value)
            case "identifySpeakers": identifySpeakers = try boolean(key, value)
            case "allowDownloads": allowDownloads = try boolean(key, value)
            default:
                throw CommandLineError(
                    "\(path): unknown key: \(key) (known keys: \(Self.fileKeys.joined(separator: ", ")))"
                )
            }
        }
    }

    // MARK: - Contrôle des valeurs

    /// - Parameter source: ce qui a fourni la valeur, nommé dans le message.
    public static func number(
        _ raw: String, source: String, minimum: Double? = nil, maximum: Double? = nil
    ) throws -> Double {
        // `Double("inf")` s'analyse sans erreur et piège ensuite exactement comme une valeur
        // négative à la conversion en entier non signé ; « 0,7 » n'est pas un nombre ici.
        guard let value = Double(raw), value.isFinite else {
            throw CommandLineError("\(source) expects a number, got: \(raw)")
        }
        if let minimum, value < minimum {
            throw CommandLineError("\(source) must be >= \(format(minimum))")
        }
        if let maximum, value > maximum {
            throw CommandLineError("\(source) must be <= \(format(maximum))")
        }
        return value
    }

    public static func integer(_ raw: String, source: String, minimum: Int) throws -> Int {
        guard let value = Int(raw) else {
            throw CommandLineError("\(source) expects an integer, got: \(raw)")
        }
        guard value >= minimum else { throw CommandLineError("\(source) must be >= \(minimum)") }
        return value
    }

    /// Un identifiant inconnu retombait sur le modèle par défaut, mais restait écrit en base
    /// et dans les exports : une comparaison opposait le même modèle à lui-même et annonçait
    /// un accord de 100 %.
    public static func transcriptionModel(_ raw: String, source: String) throws -> String {
        let known = transcriptionModelIds
        guard known.contains(raw) else {
            throw CommandLineError(
                "\(source): unknown model: \(raw) (expected one of: \(known.joined(separator: ", ")))")
        }
        return raw
    }

    /// Code de langue ISO, avec sa région éventuelle (`fr`, `pt-BR`).
    public static func language(_ raw: String, source: String) throws -> String {
        guard raw.range(of: "^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})*$", options: .regularExpression)
            != nil
        else {
            throw CommandLineError("\(source) expects a language code such as fr or en, got: \(raw)")
        }
        return raw
    }

    /// Sources de capture. Toute valeur inconnue, « sytem » compris, enregistrait le micro
    /// sans un mot : le script qui croyait capter le son du système n'avait que le micro.
    /// Les anciennes valeurs françaises restent acceptées pour les scripts déjà écrits.
    public static func captureSources(_ raw: String, source: String) throws -> CaptureSources {
        switch raw {
        case "mic", "microphone", "micro": return .microphoneOnly
        case "system", "systeme": return .systemOnly
        case "both", "les-deux": return .both
        default:
            throw CommandLineError("\(source): unknown sources: \(raw) (expected mic, system or both)")
        }
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    // MARK: - Réglages dérivés

    public var workspace: Workspace {
        workspacePath.map { Workspace(root: URL(fileURLWithPath: $0)) } ?? .default()
    }

    /// Réglages d'export : dates et noms de langue en anglais, comme les libellés, pour
    /// qu'un en-tête ne mêle pas deux langues.
    public var exportOptions: ExportOptions {
        var options = ExportOptions.default
        options.locale = Locale(identifier: "en_US_POSIX")
        return options
    }

    public var processingOptions: ProcessingOptions {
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
