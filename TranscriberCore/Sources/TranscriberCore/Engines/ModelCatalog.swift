import CoreML
import FluidAudio
import Foundation

/// Langues qu'un modèle de transcription traite, et la qualité mesurée pour chacune.
///
/// « 25 langues européennes » se lisait comme une promesse uniforme, alors que le taux de mots
/// erronés va de 3 % en italien à 35 % en grec sur la même lecture. L'utilisateur doit
/// l'apprendre avant de choisir, pas en relisant une transcription.
public struct LanguageCoverage: Sendable, Hashable {

    /// Trois paliers, mesurés sur FLEURS (15 énoncés lus par langue, langue imposée) :
    /// moins de 10 % de mots erronés, de 10 à 15 %, au-delà. Sur une parole spontanée, les
    /// taux sont plus élevés que sur ces lectures.
    public enum Quality: Int, Sendable, Hashable, Comparable, CaseIterable {
        case limited = 0
        case fair = 1
        case good = 2

        public static func < (lhs: Quality, rhs: Quality) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Qualité par code de langue ISO 639-1.
    public let qualities: [String: Quality]

    public init(qualities: [String: Quality]) {
        self.qualities = qualities
    }

    /// Codes pris en charge, des mieux servis aux moins bien servis.
    public var supportedCodes: [String] {
        qualities.keys.sorted { lhs, rhs in
            let left = qualities[lhs] ?? .limited
            let right = qualities[rhs] ?? .limited
            return left != right ? left > right : lhs < rhs
        }
    }

    public func quality(for code: String) -> Quality? {
        qualities[code.lowercased()]
    }

    public func supports(_ code: String) -> Bool {
        quality(for: code) != nil
    }

    /// Vrai pour un modèle qui ne traite qu'une langue.
    public var isSingleLanguage: Bool { qualities.count == 1 }

    /// Limite propre à une langue, au-delà du simple palier.
    ///
    /// Le vocabulaire du modèle multilingue ne contient pas le sigma final : le grec perd son
    /// « ς » dans presque chaque phrase, et aucun traitement après coup ne peut le rétablir.
    public func caveat(for code: String) -> String? {
        guard code.lowercased() == "el", supports("el"), qualities.count > 1 else { return nil }
        return NSLocalizedString(
            "model.caveat.greekSigma", bundle: .module,
            value:
                "Greek: the model never writes the final sigma (ς), so words such as “τους” come out as “του”.",
            comment: "Warning about the multilingual transcription model and Greek.")
    }

    /// Résumé lisible, dans la langue de l'interface, des langues les mieux et les moins
    /// bien servies.
    public var summary: String {
        let good = supportedCodes.filter { qualities[$0] == .good }
        let limited = supportedCodes.filter { qualities[$0] == .limited }
        // Les noms viennent du système, dans la langue de l'interface et avec sa casse : en
        // français, un nom de langue s'écrit en minuscules au milieu d'une phrase.
        func name(_ code: String) -> String {
            Locale.current.localizedString(forLanguageCode: code) ?? code
        }
        func names(_ codes: [String]) -> String {
            ListFormatter.localizedString(byJoining: codes.map(name))
        }
        if isSingleLanguage, let only = supportedCodes.first {
            return String(
                format: NSLocalizedString(
                    "model.languages.single", bundle: .module, value: "Transcribes %@ only.",
                    comment: "%@: language name, such as English."),
                name(only))
        }
        var sentences: [String] = []
        if !good.isEmpty {
            sentences.append(
                String(
                    format: NSLocalizedString(
                        "model.languages.best", bundle: .module, value: "Most accurate in %@.",
                        comment: "%@: list of language names."),
                    names(good)))
        }
        if !limited.isEmpty {
            sentences.append(
                String(
                    format: NSLocalizedString(
                        "model.languages.weaker", bundle: .module,
                        value: "Noticeably less accurate in %@.",
                        comment: "%@: list of language names."),
                    names(limited)))
        }
        return sentences.joined(separator: " ")
    }
}

/// Gestionnaire de modèles (ASR-02) : présence, taille sur disque, téléchargement explicite,
/// suppression. Aucun téléchargement n'est déclenché sans action ou accord de l'utilisateur.
public struct ModelDescriptor: Sendable, Identifiable, Hashable {
    public enum Role: String, Sendable {
        case transcription
        case diarization
        case voiceActivity
    }

    public let id: String
    public let name: String
    public let role: Role
    public let details: String
    /// Taille du téléchargement arrondie au mégaoctet, pour l'affichage.
    public let approximateSizeMB: Int
    /// Emplacement de l'exemplaire que gère l'application, dans l'espace de travail.
    public let directory: URL
    /// Taille exacte du téléchargement, somme des fichiers figés.
    public let downloadSizeBytes: Int64
    /// Langues traitées, pour un modèle de transcription.
    public let languages: LanguageCoverage?
    let manifest: ModelManifest?

    init(
        id: String, name: String, role: Role, details: String, approximateSizeMB: Int,
        directory: URL
    ) {
        self.init(
            id: id, name: name, role: role, details: details, directory: directory,
            downloadSizeBytes: Int64(approximateSizeMB) * 1_000_000, languages: nil,
            manifest: nil)
    }

    init(
        id: String, name: String, role: Role, details: String, directory: URL,
        downloadSizeBytes: Int64, languages: LanguageCoverage?, manifest: ModelManifest?
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.details = details
        self.directory = directory
        self.downloadSizeBytes = downloadSizeBytes
        self.approximateSizeMB = Int((Double(downloadSizeBytes) / 1_000_000).rounded())
        self.languages = languages
        self.manifest = manifest
    }
}

/// Où se trouve l'exemplaire utilisable d'un modèle.
public enum ModelLocation: String, Sendable, Hashable {
    /// Dans `Models/` de l'espace de travail : l'application le gère.
    case workspace
    /// Dans l'ancien dossier commun de FluidAudio, d'avant la version 1.0. Il reste utilisé
    /// tel quel ; le déplacer est une décision de l'utilisateur.
    case legacy
}

public struct ModelState: Sendable, Hashable, Identifiable {
    public var id: String { descriptor.id }
    public let descriptor: ModelDescriptor
    /// Vrai quand tous les fichiers du modèle sont là, à leur taille : un téléchargement
    /// coupé n'est pas une installation.
    public let isInstalled: Bool
    public let sizeOnDiskBytes: Int64
    /// Emplacement de l'exemplaire utilisable, nul quand le modèle n'est pas installé.
    public let location: ModelLocation?
    /// Vrai quand un téléchargement interrompu attend d'être repris.
    public let hasInterruptedDownload: Bool
}

/// Conseil sur l'usage d'un modèle pour une langue donnée.
public enum ModelLanguageAdvice: Sendable, Hashable {
    /// Aucune langue imposée : le modèle détecte.
    case automatic
    /// La langue est prise en charge, avec ce palier de qualité.
    case supported(LanguageCoverage.Quality)
    /// Le modèle ne traite pas cette langue : il en ferait des mots d'une autre.
    case unsupported
}

/// Copie d'un modèle laissée dans l'ancien dossier commun de FluidAudio.
public struct LegacyModelCopy: Sendable, Hashable, Identifiable {
    public var id: String { folderName }
    public let folderName: String
    public let url: URL
    public let sizeOnDiskBytes: Int64
    /// Modèle correspondant, nul pour un dossier que l'application n'utilise plus (la tête
    /// CTC que FluidAudio téléchargeait avec le modèle 110M).
    public let descriptor: ModelDescriptor?
    /// Vrai quand tous les fichiers attendus sont là, à leur taille. Seule la vérification
    /// des empreintes, faite à l'adoption, dit s'ils sont identiques à la révision figée.
    public let isComplete: Bool
}

public enum ModelCatalog {

    // MARK: - Emplacement

    /// Réglages partagés du processus, protégés par un verrou.
    final class Settings: @unchecked Sendable {
        private let lock = NSLock()
        private var root: URL?
        private var legacy: URL?
        /// Refusé tant qu'un hôte ne l'a pas donné : l'application le pose depuis son réglage
        /// au lancement, la ligne de commande seulement sur demande. Les moteurs installant
        /// désormais eux-mêmes un modèle manquant, un hôte qui oublierait de le poser ne doit
        /// rien télécharger.
        private var allowed = false

        var modelsDirectory: URL {
            get {
                lock.lock()
                defer { lock.unlock() }
                return root ?? Workspace.default().modelsDirectory
            }
            set {
                lock.lock()
                root = newValue
                lock.unlock()
            }
        }

        /// Ancien emplacement imposé, pour les tests : sans lui, l'état d'un modèle dépendrait
        /// de ce que la machine qui les exécute a déjà téléchargé.
        var legacyOverride: URL? {
            get {
                lock.lock()
                defer { lock.unlock() }
                return legacy
            }
            set {
                lock.lock()
                legacy = newValue
                lock.unlock()
            }
        }

        /// Racine explicitement fixée, nulle quand l'espace par défaut s'applique.
        var configuredRoot: URL? {
            get {
                lock.lock()
                defer { lock.unlock() }
                return root
            }
            set {
                lock.lock()
                root = newValue
                lock.unlock()
            }
        }

        var downloadsAllowed: Bool {
            get {
                lock.lock()
                defer { lock.unlock() }
                return allowed
            }
            set {
                lock.lock()
                allowed = newValue
                lock.unlock()
            }
        }
    }

    static let settings = Settings()

    /// Racine des modèles : `Models/` de l'espace de travail.
    ///
    /// Les modèles allaient dans `~/Library/Application Support/FluidAudio/Models`, hors de
    /// l'espace de travail : déplacer l'archive ne les emportait pas, et désinstaller les y
    /// laissait, dans un dossier partagé avec toute autre application bâtie sur FluidAudio.
    public static var modelsDirectory: URL { settings.modelsDirectory }

    /// Fixe la racine des modèles. L'application et la ligne de commande l'appellent avec
    /// le dossier `Models/` de leur espace de travail, avant de construire un moteur : les
    /// moteurs lisent l'emplacement à leur création.
    public static func useModelsDirectory(_ directory: URL) {
        lockEngineNetwork()
        settings.modelsDirectory = directory.standardizedFileURL
    }

    /// Ancien emplacement, celui que FluidAudio choisit par défaut.
    public static var legacyModelsDirectory: URL {
        settings.legacyOverride ?? MLModelConfigurationUtils.defaultModelsDirectory()
    }

    // MARK: - Catalogue

    /// Modèle de transcription retenu quand aucun n'est choisi, ou qu'un identifiant inconnu
    /// traîne dans un réglage ancien.
    public static let defaultTranscriptionModelId = "parakeet-tdt-0.6b-v3"

    /// Qualité mesurée du modèle multilingue, langue par langue. Voir `LanguageCoverage`.
    static let multilingualCoverage = LanguageCoverage(qualities: [
        "it": .good, "de": .good, "pt": .good, "en": .good, "es": .good, "uk": .good,
        "fr": .good, "bg": .good, "nl": .good, "ru": .good, "pl": .good, "cs": .good,
        "sk": .fair, "hr": .fair, "fi": .fair, "et": .fair, "ro": .fair,
        "hu": .limited, "da": .limited, "sv": .limited, "lt": .limited, "sl": .limited,
        "mt": .limited, "lv": .limited, "el": .limited,
    ])

    static let englishOnly = LanguageCoverage(qualities: ["en": .good])

    /// Nom d'un modèle qui ne traite que l'anglais. Le sélecteur de modèle n'affiche que les
    /// noms : sans la mention, le modèle léger passait pour une version rapide du
    /// multilingue, et transcrivait le français en mots anglais.
    private static func englishOnlyName(_ base: String) -> String {
        String(
            format: NSLocalizedString(
                "model.name.englishOnly", bundle: .module, value: "%@ (English only)",
                comment: "Name of a transcription model that only handles English. %@: model name."),
            base)
    }

    private static func make(
        id: String, name: String, role: ModelDescriptor.Role, details: String,
        languages: LanguageCoverage?, manifest: ModelManifest
    ) -> ModelDescriptor {
        ModelDescriptor(
            id: id, name: name, role: role, details: details,
            directory: modelsDirectory.appendingPathComponent(manifest.folder, isDirectory: true),
            downloadSizeBytes: manifest.totalBytes, languages: languages, manifest: manifest)
    }

    public static var descriptors: [ModelDescriptor] {
        lockEngineNetwork()
        return [
            make(
                id: "parakeet-tdt-0.6b-v3",
                name: "Parakeet TDT 0.6B v3",
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeet.details", bundle: .module,
                    value:
                        "25 European languages including French. Native punctuation, casing and word-level timestamps. Almost no hallucination on silence.",
                    comment: ""),
                languages: multilingualCoverage,
                manifest: .parakeetV3),
            make(
                id: "parakeet-tdt-ctc-110m",
                name: englishOnlyName("Parakeet TDT-CTC 110M"),
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeet110m.details.v2", bundle: .module,
                    value:
                        "English only: any other language comes out as English-sounding words. Smaller download and faster processing, less accurate than the 0.6B models.",
                    comment: "Description of the lightweight transcription model."),
                languages: englishOnly,
                manifest: .parakeet110m),
            make(
                id: "parakeet-tdt-0.6b-v2",
                name: englishOnlyName("Parakeet TDT 0.6B v2"),
                role: .transcription,
                details: NSLocalizedString(
                    "model.parakeetV2.details", bundle: .module,
                    value: "English-only version, faster on pure English.", comment: ""),
                languages: englishOnly,
                manifest: .parakeetV2),
            make(
                id: "pyannote-community-1",
                name: "Pyannote community-1",
                role: .diarization,
                details: NSLocalizedString(
                    "model.diarizer.details", bundle: .module,
                    value:
                        "Segmentation, voice embeddings and VBx clustering. The default diarization engine.",
                    comment: ""),
                languages: nil,
                manifest: .diarizer),
            make(
                id: "silero-vad",
                name: "Silero VAD",
                role: .voiceActivity,
                details: NSLocalizedString(
                    "model.vad.details", bundle: .module,
                    value:
                        "Speech detection: lets silence be skipped before transcription, for faster processing.",
                    comment: ""),
                languages: nil,
                manifest: .voiceActivity),
        ]
    }

    public static func descriptor(id: String) -> ModelDescriptor? {
        descriptors.first { $0.id == id }
    }

    /// Modèle de transcription désigné par son identifiant, ou erreur qui liste les
    /// identifiants valides.
    ///
    /// Un identifiant inconnu retombait en silence sur la v3 tout en restant enregistré tel
    /// quel : une faute de frappe produisait une comparaison des deux mêmes modèles et des
    /// exports qui nommaient un modèle inexistant.
    public static func transcriptionDescriptor(id: String) throws -> ModelDescriptor {
        guard let descriptor = descriptor(id: id), descriptor.role == .transcription else {
            throw TranscriberError.unknownModel(id)
        }
        return descriptor
    }

    /// Conseil d'usage d'un modèle pour une langue : `.unsupported` dit qu'il en ferait des
    /// mots d'une autre langue, ce que rien n'annonçait pour le modèle léger.
    public static func advice(forModel id: String, language: String?) -> ModelLanguageAdvice {
        guard let language, !language.isEmpty, language != "auto" else { return .automatic }
        guard let coverage = descriptor(id: id)?.languages else { return .automatic }
        guard let quality = coverage.quality(for: language) else { return .unsupported }
        return .supported(quality)
    }

    // MARK: - État

    private static var diarizer: ModelDescriptor? { descriptor(id: "pyannote-community-1") }
    static var voiceActivity: ModelDescriptor? { descriptor(id: "silero-vad") }

    /// Vrai quand chaque fichier du manifeste est là, à sa taille.
    static func isComplete(_ directory: URL, manifest: ModelManifest) -> Bool {
        manifest.files.allSatisfy { file in
            ModelInstaller.fileSize(directory.appendingPathComponent(file.path)) == file.size
        }
    }

    /// Exemplaire utilisable : celui de l'espace de travail s'il est complet, sinon celui de
    /// l'ancien dossier de FluidAudio s'il est complet.
    static func usableCopy(of descriptor: ModelDescriptor) -> (URL, ModelLocation)? {
        guard let manifest = descriptor.manifest else { return nil }
        let managed = modelsDirectory.appendingPathComponent(manifest.folder, isDirectory: true)
        if isComplete(managed, manifest: manifest) { return (managed, .workspace) }
        let legacy = legacyModelsDirectory.appendingPathComponent(manifest.folder, isDirectory: true)
        if legacy.standardizedFileURL != managed.standardizedFileURL,
            isComplete(legacy, manifest: manifest)
        {
            return (legacy, .legacy)
        }
        return nil
    }

    public static func state(of descriptor: ModelDescriptor) -> ModelState {
        let current = self.descriptor(id: descriptor.id) ?? descriptor
        let usable = usableCopy(of: current)
        let staging = current.manifest.map {
            ModelInstaller.stagingDirectory(for: $0, in: modelsDirectory)
        }
        return ModelState(
            descriptor: current,
            isInstalled: usable != nil,
            sizeOnDiskBytes: usable.map { directorySize($0.0) } ?? 0,
            location: usable?.1,
            hasInterruptedDownload: staging.map { directorySize($0) > 0 } ?? false)
    }

    public static func states() -> [ModelState] {
        descriptors.map(state(of:))
    }

    // MARK: - Emplacements donnés aux moteurs

    /// FluidAudio ne doit jamais télécharger lui-même : il tire ses fichiers de la branche
    /// principale des dépôts, sans empreinte. Son verrou hors ligne reste donc armé en
    /// permanence, et seul `install` télécharge, à la révision figée, y compris quand un
    /// moteur demande un modèle manquant.
    static func lockEngineNetwork() {
        if !ModelHub.offlineMode { ModelHub.offlineMode = true }
    }

    /// Dossier d'un modèle de transcription, tel que l'attend `AsrModels` (le dossier du modèle
    /// lui-même, dont il ne retient que le parent), sans rien installer. Les moteurs passent
    /// par `transcriptionModelDirectory(forModel:explicitDirectory:)`, qui installe au besoin.
    ///
    /// Un identifiant hors catalogue reçoit lui aussi un dossier sous la racine de l'espace de
    /// travail : sans cela, un outil retomberait en silence sur le dossier commun de
    /// FluidAudio.
    public static func engineDirectory(forTranscriptionModel id: String) -> URL {
        lockEngineNetwork()
        guard let descriptor = descriptor(id: id), descriptor.role == .transcription else {
            return modelsDirectory.appendingPathComponent(id, isDirectory: true)
        }
        return usableCopy(of: descriptor)?.0 ?? descriptor.directory
    }

    /// Racine où se trouve `speaker-diarization/`, sans rien installer.
    public static var diarizationModelsDirectory: URL {
        lockEngineNetwork()
        guard let diarizer else { return modelsDirectory }
        return (usableCopy(of: diarizer)?.0 ?? diarizer.directory).deletingLastPathComponent()
    }

    // MARK: - Chargement par les moteurs

    /// Dossier du modèle de transcription qu'un moteur s'apprête à charger.
    ///
    /// Point de passage unique des moteurs vers leurs modèles. Sans dossier imposé, le modèle
    /// doit être connu du catalogue ; s'il manque, il est installé (révision figée, empreintes
    /// vérifiées) quand l'utilisateur l'a permis, sinon l'échec le nomme avec son remède. Le
    /// verrou de FluidAudio étant permanent, rien d'autre n'installe un modèle manquant : sans
    /// ce passage, le réglage « Autoriser le téléchargement des modèles » ne faisait plus rien,
    /// et un Mac neuf ne transcrivait aucun fichier.
    ///
    /// Le dossier est lu au chargement, non à la construction du moteur : un modèle installé,
    /// repris de l'ancien dossier ou déplacé avec l'espace de travail entre-temps est trouvé.
    /// Un dossier imposé (essais, outils) est pris tel quel.
    public static func transcriptionModelDirectory(forModel id: String, explicitDirectory: URL?)
        async throws -> URL
    {
        lockEngineNetwork()
        if let explicitDirectory { return explicitDirectory }
        let descriptor = try transcriptionDescriptor(id: id)
        try await ensureInstalled([descriptor])
        return usableCopy(of: descriptor)?.0 ?? descriptor.directory
    }

    /// Racine où le diariseur cherche `speaker-diarization/`, selon la même règle.
    public static func diarizationModelsRoot(explicitDirectory: URL?) async throws -> URL {
        lockEngineNetwork()
        if let explicitDirectory { return explicitDirectory }
        guard let diarizer else { return modelsDirectory }
        try await ensureInstalled([diarizer])
        return (usableCopy(of: diarizer)?.0 ?? diarizer.directory).deletingLastPathComponent()
    }

    /// Erreur à remonter quand un moteur n'a pas pu charger son modèle.
    ///
    /// Un modèle absent faisait échouer le chargement sur « FluidAudio offline mode: required
    /// models missing for … », en anglais et sans remède : ce cas devient `modelNotInstalled`,
    /// qui nomme le modèle et dit où l'obtenir. Les erreurs du catalogue passent telles
    /// quelles ; les autres gardent l'explication du moteur.
    public static func engineLoadError(_ error: Error, modelId: String, displayName: String)
        -> Error
    {
        if error is CancellationError || error is TranscriberError { return error }
        if let failure = error as? DownloadError {
            switch failure {
            case .modelMissing(let folder, _):
                let missing =
                    descriptors.first { $0.manifest?.folder == folder } ?? descriptor(id: modelId)
                return TranscriberError.modelNotInstalled(
                    name: missing?.name ?? displayName, id: missing?.id ?? modelId)
            case .networkDisabled:
                return TranscriberError.modelNotInstalled(
                    name: descriptor(id: modelId)?.name ?? displayName, id: modelId)
            default:
                break
            }
        }
        return TranscriberError.modelUnavailable("\(displayName): \(error.localizedDescription)")
    }

    /// Détecteur de parole chargé depuis l'exemplaire installé, sans passer par le
    /// téléchargeur de FluidAudio.
    ///
    /// Comme les autres modèles, il est installé au besoin quand l'utilisateur l'a permis :
    /// avant la 1.0, FluidAudio le téléchargeait au premier usage, et « Ignorer les silences »
    /// serait resté sans effet une fois ce téléchargement interdit.
    public static func makeVoiceActivityManager(config: VadConfig = .default) async throws
        -> VadManager
    {
        lockEngineNetwork()
        if let voiceActivity { try await ensureInstalled([voiceActivity]) }
        guard let voiceActivity, let (directory, _) = usableCopy(of: voiceActivity) else {
            let name = voiceActivity?.name ?? "Silero VAD"
            throw TranscriberError.modelNotInstalled(name: name, id: "silero-vad")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = config.computeUnits
        configuration.allowLowPrecisionAccumulationOnGPU = true
        let model = try await MLModel.load(
            contentsOf: directory.appendingPathComponent(ModelNames.VAD.sileroVadFile),
            configuration: configuration)
        return VadManager(config: config, vadModel: model)
    }

    // MARK: - Modèles requis

    /// Modèles qu'un traitement demande : le modèle de transcription choisi, le diariseur, et
    /// le détecteur de parole quand les silences sont retirés.
    ///
    /// Sert à les proposer au premier lancement, avec leur taille réelle, plutôt que de
    /// laisser le premier fichier déclencher en silence un téléchargement d'un demi-gigaoctet
    /// sous une barre figée à « Diarisation 45 % ».
    public static func requiredModels(transcriptionModelId: String, skipsSilences: Bool = false)
        -> [ModelDescriptor]
    {
        let transcription =
            (try? transcriptionDescriptor(id: transcriptionModelId))
            ?? descriptor(id: defaultTranscriptionModelId)
        var required = [transcription, diarizer].compactMap { $0 }
        if skipsSilences, let voiceActivity { required.append(voiceActivity) }
        return required
    }

    /// Parmi les modèles donnés, ceux qui ne sont pas installés.
    public static func missingModels(among descriptors: [ModelDescriptor]) -> [ModelDescriptor] {
        descriptors.filter { !state(of: $0).isInstalled }
    }

    /// Installe ce qui manque, si l'utilisateur a permis les téléchargements automatiques.
    ///
    /// Sans cet accord, l'échec nomme le modèle et le remède plutôt que de laisser FluidAudio
    /// échouer sur un message technique en anglais. Un modèle déjà en cours de téléchargement
    /// (bouton Télécharger, autre traitement) est attendu dans tous les cas : ce
    /// téléchargement a déjà son accord, et en refuser l'attente ferait échouer un traitement
    /// à quelques secondes de la fin. Sans accord, rien n'est jamais lancé ni prolongé :
    /// l'attente seule, qui finit sur « modèle non installé » si l'utilisateur annule.
    public static func ensureInstalled(
        _ descriptors: [ModelDescriptor],
        progress: (@Sendable (ModelDescriptor, ModelInstallProgress) -> Void)? = nil
    ) async throws {
        try await ensureInstalled(descriptors, installer: ModelInstaller(), progress: progress)
    }

    /// Même règle, avec un téléchargeur donné : les tests y passent un transport d'essai.
    static func ensureInstalled(
        _ descriptors: [ModelDescriptor], installer: ModelInstaller,
        progress: (@Sendable (ModelDescriptor, ModelInstallProgress) -> Void)?
    ) async throws {
        for descriptor in missingModels(among: descriptors) {
            if downloadsAllowed {
                try await install(
                    descriptor, into: modelsDirectory, installer: installer,
                    progress: { progress?(descriptor, $0) })
                continue
            }
            if let manifest = (self.descriptor(id: descriptor.id) ?? descriptor).manifest {
                do {
                    try await ModelInstallations.shared.join(
                        installationKey(manifest, in: modelsDirectory),
                        progress: { progress?(descriptor, $0) }, operation: nil)
                } catch is ModelInstallations.NothingToJoin {
                } catch is CancellationError where !Task.isCancelled {
                    // Téléchargement annulé par celui qui l'avait lancé : le modèle manque,
                    // et l'échec doit le dire plutôt qu'une annulation que personne ici n'a
                    // demandée.
                }
            }
            guard state(of: descriptor).isInstalled else {
                throw TranscriberError.modelNotInstalled(name: descriptor.name, id: descriptor.id)
            }
        }
    }

    // MARK: - Accord pour les téléchargements automatiques

    /// Accord de l'utilisateur pour qu'un modèle manquant soit téléchargé quand une
    /// transcription le demande : traitement d'un fichier, comparaison de modèles, texte en
    /// direct (Réglages ▸ Confidentialité ▸ Autoriser le téléchargement des modèles, ou
    /// `--allow-downloads` en ligne de commande). Refusé tant qu'un hôte ne l'a pas donné.
    ///
    /// Un téléchargement demandé explicitement (bouton « Télécharger », `transcriber models
    /// install`) n'en dépend pas : le geste est l'accord. Le verrou de FluidAudio, lui, reste
    /// armé quoi qu'il arrive, pour qu'aucun chemin ne contourne la révision figée.
    public static func setDownloadsAllowed(_ allowed: Bool) {
        lockEngineNetwork()
        settings.downloadsAllowed = allowed
    }

    public static var downloadsAllowed: Bool {
        settings.downloadsAllowed
    }

    /// Vrai quand ce modèle est en cours d'installation dans l'espace de travail, lancée par
    /// les réglages, un traitement ou une comparaison : l'interface peut montrer le
    /// téléchargement en cours au lieu d'en proposer un second.
    public static func isInstalling(_ descriptor: ModelDescriptor) -> Bool {
        guard let manifest = (self.descriptor(id: descriptor.id) ?? descriptor).manifest else {
            return false
        }
        return ModelInstallations.shared.isRunning(installationKey(manifest, in: modelsDirectory))
    }

    /// Une installation par dossier de destination.
    static func installationKey(_ manifest: ModelManifest, in root: URL) -> String {
        root.appendingPathComponent(manifest.folder, isDirectory: true).standardizedFileURL.path
    }

    // MARK: - Installation

    /// Téléchargement explicite d'un modèle.
    public static func install(_ descriptor: ModelDescriptor) async throws {
        try await install(descriptor, progress: nil)
    }

    /// Téléchargement explicite, avec l'avancement en octets.
    ///
    /// Chaque fichier vient de la révision figée et est vérifié par son empreinte ; le Mac
    /// reste éveillé le temps du téléchargement. Une installation du même modèle déjà en cours
    /// est rejointe plutôt que doublée (voir `ModelInstallations`), et l'annulation de la tâche
    /// qui attend la quitte sans l'arrêter pour les autres.
    public static func install(
        _ descriptor: ModelDescriptor,
        progress: (@Sendable (ModelInstallProgress) -> Void)?
    ) async throws {
        try await install(
            descriptor, into: modelsDirectory, installer: ModelInstaller(), progress: progress)
    }

    static func install(
        _ descriptor: ModelDescriptor, into root: URL, installer: ModelInstaller,
        progress: (@Sendable (ModelInstallProgress) -> Void)?
    ) async throws {
        guard let manifest = self.descriptor(id: descriptor.id)?.manifest ?? descriptor.manifest
        else {
            throw TranscriberError.modelUnavailable(descriptor.name)
        }
        lockEngineNetwork()
        let destination = root.appendingPathComponent(manifest.folder, isDirectory: true)
        try await ModelInstallations.shared.join(
            installationKey(manifest, in: root), progress: progress
        ) { report in
            // Une demande arrivée juste après la fin d'une autre trouve le modèle en place :
            // rien n'est retéléchargé.
            if isComplete(destination, manifest: manifest) { return }
            let activity = ActivityGuard.hold(.downloading)
            defer { activity.release() }
            try await installer.install(manifest, into: root, progress: report)
        }
    }

    /// Retire l'exemplaire de l'espace de travail. Une copie restée dans l'ancien dossier de
    /// FluidAudio n'est jamais touchée ici : d'autres applications peuvent s'en servir.
    public static func remove(_ descriptor: ModelDescriptor) throws {
        let manager = FileManager.default
        let current = self.descriptor(id: descriptor.id) ?? descriptor
        if manager.fileExists(atPath: current.directory.path) {
            try manager.removeItem(at: current.directory)
        }
        if let manifest = current.manifest {
            let staging = ModelInstaller.stagingDirectory(for: manifest, in: modelsDirectory)
            if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
        }
    }

    // MARK: - Ancien emplacement

    /// Dossier que FluidAudio téléchargeait avec le modèle 110M et que rien n'utilise.
    static let orphanedLegacyFolders = ["parakeet-ctc-110m-coreml"]

    /// Copies trouvées dans l'ancien dossier commun de FluidAudio.
    ///
    /// Rien n'est déplacé de soi-même : ce dossier peut servir à d'autres applications, et le
    /// vider sans prévenir pourrait les casser.
    public static func legacyModelCopies(in legacyRoot: URL = legacyModelsDirectory)
        -> [LegacyModelCopy]
    {
        var copies: [LegacyModelCopy] = []
        for descriptor in descriptors {
            guard let manifest = descriptor.manifest else { continue }
            let folder = legacyRoot.appendingPathComponent(manifest.folder, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path),
                folder.standardizedFileURL != descriptor.directory.standardizedFileURL
            else { continue }
            copies.append(
                LegacyModelCopy(
                    folderName: manifest.folder, url: folder, sizeOnDiskBytes: directorySize(folder),
                    descriptor: descriptor, isComplete: isComplete(folder, manifest: manifest)))
        }
        for name in orphanedLegacyFolders {
            let folder = legacyRoot.appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.fileExists(atPath: folder.path) else { continue }
            copies.append(
                LegacyModelCopy(
                    folderName: name, url: folder, sizeOnDiskBytes: directorySize(folder),
                    descriptor: nil, isComplete: false))
        }
        return copies
    }

    /// Reprend une copie de l'ancien dossier dans l'espace de travail, après avoir vérifié
    /// chaque fichier contre la révision figée. Une copie d'une autre révision est refusée :
    /// il faut alors télécharger.
    ///
    /// Les fichiers sont clonés (instantané et sans espace supplémentaire sur un même volume
    /// APFS) ; `removingOriginal` efface ensuite la copie d'origine.
    public static func adopt(
        _ copy: LegacyModelCopy, removingOriginal: Bool,
        progress: (@Sendable (ModelInstallProgress) -> Void)? = nil
    ) async throws {
        try await adopt(copy, into: modelsDirectory, removingOriginal: removingOriginal, progress: progress)
    }

    static func adopt(
        _ copy: LegacyModelCopy, into root: URL, removingOriginal: Bool,
        progress: (@Sendable (ModelInstallProgress) -> Void)?
    ) async throws {
        guard let descriptor = copy.descriptor, let manifest = descriptor.manifest else {
            throw TranscriberError.modelUnavailable(copy.folderName)
        }
        let staging = root.appendingPathComponent(".adopting", isDirectory: true)
            .appendingPathComponent(manifest.folder, isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }

        var verified: Int64 = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let source = copy.url.appendingPathComponent(file.path)
            guard ModelInstaller.fileSize(source) == file.size,
                try ModelInstaller.sha256(ofFileAt: source) == file.sha256
            else {
                throw TranscriberError.invalidOperation(
                    String(
                        format: NSLocalizedString(
                            "model.legacyCopyDiffers", bundle: .module,
                            value:
                                "The copy of %@ found in the former FluidAudio folder differs from the version Transcriber uses. Download the model instead.",
                            comment: "%@: model name."),
                        descriptor.name))
            }
            let target = staging.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
            verified += file.size
            progress?(
                ModelInstallProgress(
                    stage: .verifying, completedBytes: verified, totalBytes: manifest.totalBytes))
        }
        try ModelInstaller.place(
            staging, as: root.appendingPathComponent(manifest.folder, isDirectory: true))
        if removingOriginal { try FileManager.default.removeItem(at: copy.url) }
    }

    /// Efface une copie de l'ancien dossier, à la demande de l'utilisateur. Seuls les dossiers
    /// que l'application connaît sont acceptés : un chemin quelconque n'est jamais effacé.
    public static func removeLegacyCopy(_ copy: LegacyModelCopy) throws {
        let known = Set(descriptors.compactMap { $0.manifest?.folder } + orphanedLegacyFolders)
        guard known.contains(copy.url.lastPathComponent),
            copy.url.standardizedFileURL != modelsDirectory
                .appendingPathComponent(copy.url.lastPathComponent).standardizedFileURL
        else { return }
        try FileManager.default.removeItem(at: copy.url)
    }

    // MARK: - Taille

    public static func directorySize(_ url: URL) -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
                options: [.skipsHiddenFiles])
        else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [
                .totalFileAllocatedSizeKey, .fileSizeKey,
            ])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
