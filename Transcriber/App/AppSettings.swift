import CoreML
import Foundation
import SwiftUI
import TranscriberCore

/// Réglages persistants (section 4.12). Stockés dans le domaine de préférences du bundle.
@Observable
final class AppSettings {

    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var label: String {
            switch self {
            case .system: return String(
                localized: "theme.system", defaultValue: "System",
                comment: "Appearance setting: follow the light or dark appearance chosen in macOS. Use the wording macOS itself uses for this option.")
            case .light: return String(localized: "Light")
            case .dark: return String(localized: "Dark")
            }
        }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // L'ancien défaut du tour de parole minimal (0,2 s) s'écrivait dans les préférences
        // sans geste de l'utilisateur et masquait celui du moteur : retiré une fois.
        PreferenceMigration.retireStaleDefault(
            Keys.minDurationOn, staleValue: 0.2, flag: Keys.minDurationOnMigrated, in: defaults)
        self.defaultLanguage = defaults.string(forKey: Keys.defaultLanguage) ?? "auto"
        self.defaultASRModel =
            defaults.string(forKey: Keys.defaultASRModel) ?? "parakeet-tdt-0.6b-v3"
        self.clusteringThreshold = defaults.object(forKey: Keys.clusteringThreshold) as? Double ?? 0.6
        self.minDurationOn =
            defaults.object(forKey: Keys.minDurationOn) as? Double
            ?? DiarizationOptions.default.minDurationOn
        self.minDurationOff = defaults.object(forKey: Keys.minDurationOff) as? Double ?? 0.5
        self.similarityThreshold = defaults.object(forKey: Keys.similarityThreshold) as? Double ?? 0.6
        self.identifySpeakers = defaults.object(forKey: Keys.identifySpeakers) as? Bool ?? true
        self.removeFillers = defaults.object(forKey: Keys.removeFillers) as? Bool ?? false
        self.removeSilences = defaults.object(forKey: Keys.removeSilences) as? Bool ?? false
        self.lexicon = defaults.stringArray(forKey: Keys.lexicon) ?? []
        self.theme = Theme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system
        self.notifyOnCompletion = defaults.object(forKey: Keys.notifyOnCompletion) as? Bool ?? true
        self.autoStartProcessing = defaults.object(forKey: Keys.autoStartProcessing) as? Bool ?? true
        self.showConfidence = defaults.object(forKey: Keys.showConfidence) as? Bool ?? false
        self.showTimecodes = defaults.object(forKey: Keys.showTimecodes) as? Bool ?? true
        self.allowModelDownloads = defaults.object(forKey: Keys.allowModelDownloads) as? Bool ?? true
        self.workspacePath = defaults.string(forKey: Keys.workspacePath)
        self.watchedFolderPath = defaults.string(forKey: Keys.watchedFolderPath)
        self.normalizeLoudness = defaults.object(forKey: Keys.normalizeLoudness) as? Bool ?? false
        self.reduceNoise = defaults.object(forKey: Keys.reduceNoise) as? Bool ?? false
        self.computeUnitsName = defaults.string(forKey: Keys.computeUnits) ?? "auto"
        self.pedalEnabled = defaults.object(forKey: Keys.pedalEnabled) as? Bool ?? false
        self.purgeAudioAfterDays = defaults.object(forKey: Keys.purgeAudioAfterDays) as? Int ?? 0
        self.allowStreamImport = defaults.object(forKey: Keys.allowStreamImport) as? Bool ?? false
        self.diarizeByChannel = defaults.object(forKey: Keys.diarizeByChannel) as? Bool ?? true
        self.automaticCallRecording = defaults.object(forKey: Keys.automaticCallRecording) as? Bool ?? false
        self.repairLanguageDrift = defaults.object(forKey: Keys.repairLanguageDrift) as? Bool ?? true
        self.showMenuBarExtra = defaults.object(forKey: Keys.showMenuBarExtra) as? Bool ?? true
        self.callRecordingConsentGiven =
            defaults.object(forKey: Keys.callRecordingConsentGiven) as? Bool ?? false

        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Keys.pedalMapping),
            let value = try? decoder.decode(FootPedalController.Mapping.self, from: data)
        {
            self.pedalMapping = value
        } else {
            self.pedalMapping = .default
        }
        if let data = defaults.data(forKey: Keys.postProcessingScripts),
            let value = try? decoder.decode([PostProcessingScript].self, from: data)
        {
            self.postProcessingScripts = value
        } else {
            self.postProcessingScripts = []
        }
        if let data = defaults.data(forKey: Keys.noteExport),
            let value = try? decoder.decode(NoteExporter.Settings.self, from: data)
        {
            self.noteExport = value
        } else {
            self.noteExport = .default
        }
        var configuration =
            defaults.data(forKey: Keys.externalIntelligence)
            .flatMap { try? decoder.decode(ExternalIntelligence.Configuration.self, from: $0) }
            ?? ExternalIntelligence.Configuration()
        // La clé vit dans le trousseau, jamais dans les préférences, et une entrée par
        // fournisseur : l'entrée unique d'avant faisait partir la clé Anthropic chez OpenAI
        // après un changement de fournisseur. L'ancienne entrée rejoint son fournisseur.
        let keys = APIKeyStore()
        keys.migrateLegacyKey(configuredProvider: configuration.provider)
        configuration.apiKey = keys.key(for: configuration.provider)
        self.externalIntelligence = configuration

        // Le verrou hors ligne des moteurs doit etre pose des la lecture des reglages,
        // avant qu'un chargeur FluidAudio ne soit touche : sans cet appel, le reglage
        // etait affiche mais lu par personne.
        ModelCatalog.setDownloadsAllowed(allowModelDownloads)
    }

    private enum Keys {
        static let defaultLanguage = "defaultLanguage"
        static let defaultASRModel = "defaultASRModel"
        static let clusteringThreshold = "clusteringThreshold"
        static let minDurationOn = "minDurationOn"
        static let minDurationOff = "minDurationOff"
        static let similarityThreshold = "similarityThreshold"
        static let identifySpeakers = "identifySpeakers"
        static let removeFillers = "removeFillers"
        static let removeSilences = "removeSilences"
        static let lexicon = "lexicon"
        static let theme = "theme"
        static let notifyOnCompletion = "notifyOnCompletion"
        static let autoStartProcessing = "autoStartProcessing"
        static let showConfidence = "showConfidence"
        static let showTimecodes = "showTimecodes"
        static let allowModelDownloads = "allowModelDownloads"
        static let workspacePath = "workspacePath"
        static let watchedFolderPath = "watchedFolderPath"
        static let normalizeLoudness = "normalizeLoudness"
        static let reduceNoise = "reduceNoise"
        static let computeUnits = "computeUnits"
        static let pedalEnabled = "pedalEnabled"
        static let pedalMapping = "pedalMapping"
        static let postProcessingScripts = "postProcessingScripts"
        static let noteExport = "noteExport"
        static let externalIntelligence = "externalIntelligence"
        static let purgeAudioAfterDays = "purgeAudioAfterDays"
        static let allowStreamImport = "allowStreamImport"
        static let diarizeByChannel = "diarizeByChannel"
        static let automaticCallRecording = "automaticCallRecording"
        static let repairLanguageDrift = "repairLanguageDrift"
        static let showMenuBarExtra = "showMenuBarExtra"
        static let minDurationOnMigrated = "minDurationOnDefaultMigrated"
        static let callRecordingConsentGiven = "callRecordingConsentGiven"
    }

    var defaultLanguage: String { didSet { defaults.set(defaultLanguage, forKey: Keys.defaultLanguage) } }
    var defaultASRModel: String { didSet { defaults.set(defaultASRModel, forKey: Keys.defaultASRModel) } }
    var clusteringThreshold: Double { didSet { defaults.set(clusteringThreshold, forKey: Keys.clusteringThreshold) } }
    var minDurationOn: Double { didSet { defaults.set(minDurationOn, forKey: Keys.minDurationOn) } }
    var minDurationOff: Double { didSet { defaults.set(minDurationOff, forKey: Keys.minDurationOff) } }
    var similarityThreshold: Double { didSet { defaults.set(similarityThreshold, forKey: Keys.similarityThreshold) } }
    var identifySpeakers: Bool { didSet { defaults.set(identifySpeakers, forKey: Keys.identifySpeakers) } }
    var removeFillers: Bool { didSet { defaults.set(removeFillers, forKey: Keys.removeFillers) } }
    var removeSilences: Bool { didSet { defaults.set(removeSilences, forKey: Keys.removeSilences) } }
    var lexicon: [String] { didSet { defaults.set(lexicon, forKey: Keys.lexicon) } }
    var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: Keys.theme) } }
    var notifyOnCompletion: Bool { didSet { defaults.set(notifyOnCompletion, forKey: Keys.notifyOnCompletion) } }
    var autoStartProcessing: Bool { didSet { defaults.set(autoStartProcessing, forKey: Keys.autoStartProcessing) } }
    var showConfidence: Bool { didSet { defaults.set(showConfidence, forKey: Keys.showConfidence) } }
    var showTimecodes: Bool { didSet { defaults.set(showTimecodes, forKey: Keys.showTimecodes) } }
    var allowModelDownloads: Bool {
        didSet {
            defaults.set(allowModelDownloads, forKey: Keys.allowModelDownloads)
            ModelCatalog.setDownloadsAllowed(allowModelDownloads)
        }
    }
    var workspacePath: String? { didSet { defaults.set(workspacePath, forKey: Keys.workspacePath) } }
    var normalizeLoudness: Bool { didSet { defaults.set(normalizeLoudness, forKey: Keys.normalizeLoudness) } }
    var reduceNoise: Bool { didSet { defaults.set(reduceNoise, forKey: Keys.reduceNoise) } }
    var computeUnitsName: String { didSet { defaults.set(computeUnitsName, forKey: Keys.computeUnits) } }
    var pedalEnabled: Bool { didSet { defaults.set(pedalEnabled, forKey: Keys.pedalEnabled) } }
    var purgeAudioAfterDays: Int { didSet { defaults.set(purgeAudioAfterDays, forKey: Keys.purgeAudioAfterDays) } }
    var allowStreamImport: Bool { didSet { defaults.set(allowStreamImport, forKey: Keys.allowStreamImport) } }
    var diarizeByChannel: Bool { didSet { defaults.set(diarizeByChannel, forKey: Keys.diarizeByChannel) } }
    var automaticCallRecording: Bool { didSet { defaults.set(automaticCallRecording, forKey: Keys.automaticCallRecording) } }
    var repairLanguageDrift: Bool { didSet { defaults.set(repairLanguageDrift, forKey: Keys.repairLanguageDrift) } }
    var showMenuBarExtra: Bool { didSet { defaults.set(showMenuBarExtra, forKey: Keys.showMenuBarExtra) } }
    /// L'utilisateur a lu, à la première activation, comment fonctionne l'enregistrement
    /// automatique des appels et qu'il doit en informer ses interlocuteurs.
    var callRecordingConsentGiven: Bool {
        didSet { defaults.set(callRecordingConsentGiven, forKey: Keys.callRecordingConsentGiven) }
    }

    var pedalMapping: FootPedalController.Mapping {
        didSet { defaults.set(try? JSONEncoder().encode(pedalMapping), forKey: Keys.pedalMapping) }
    }

    var postProcessingScripts: [PostProcessingScript] {
        didSet {
            defaults.set(
                try? JSONEncoder().encode(postProcessingScripts), forKey: Keys.postProcessingScripts)
        }
    }

    var noteExport: NoteExporter.Settings {
        didSet { defaults.set(try? JSONEncoder().encode(noteExport), forKey: Keys.noteExport) }
    }

    var externalIntelligence: ExternalIntelligence.Configuration {
        didSet {
            // La clé ne s'écrit que lorsqu'elle change pour le même fournisseur : au
            // changement de fournisseur, la configuration arrive avec la clé du nouveau
            // (`switched(to:)`), et l'écrire sous l'ancien rangerait la clé d'un éditeur chez
            // l'autre.
            if oldValue.provider == externalIntelligence.provider,
                oldValue.apiKey != externalIntelligence.apiKey
            {
                APIKeyStore().setKey(externalIntelligence.apiKey, for: externalIntelligence.provider)
            }
            var stored = externalIntelligence
            stored.apiKey = ""
            defaults.set(try? JSONEncoder().encode(stored), forKey: Keys.externalIntelligence)
        }
    }

    /// SET-05 · Matériel d'inférence choisi par l'utilisateur.
    var computeUnits: MLComputeUnits? {
        switch computeUnitsName {
        case "cpu": return .cpuOnly
        case "ane": return .cpuAndNeuralEngine
        case "gpu": return .cpuAndGPU
        case "all": return .all
        default: return nil
        }
    }

    static let computeUnitChoices: [(id: String, label: String)] = [
        ("auto", String(localized: "Automatic")),
        ("ane", String(localized: "Neural Engine")),
        ("gpu", String(localized: "GPU")),
        ("cpu", String(localized: "CPU Only")),
        ("all", String(localized: "All Compute Units")),
    ]

    var audioEnhancement: AudioEnhancement.Options {
        AudioEnhancement.Options(normalizeLoudness: normalizeLoudness, reduceNoise: reduceNoise)
    }
    var watchedFolderPath: String? { didSet { defaults.set(watchedFolderPath, forKey: Keys.watchedFolderPath) } }

    /// « auto » est une valeur d'interface ; le moteur attend nil pour la detection
    /// automatique. La conversion se fait ici, une fois pour toutes.
    var resolvedLanguage: String? {
        defaultLanguage == "auto" ? nil : defaultLanguage
    }

    var workspace: Workspace {
        if let workspacePath { return Workspace(root: URL(fileURLWithPath: workspacePath)) }
        return .default()
    }

    var processingOptions: ProcessingOptions {
        ProcessingOptions(
            asrModelId: defaultASRModel,
            diarization: DiarizationOptions(
                clusteringThreshold: clusteringThreshold,
                minDurationOn: minDurationOn,
                minDurationOff: minDurationOff),
            postProcessing: TextPostProcessor.Options(
                lexicon: lexicon, removeFillers: removeFillers),
            identifySpeakers: identifySpeakers,
            voiceSimilarityThreshold: Float(similarityThreshold),
            removeSilences: removeSilences,
            enhancement: audioEnhancement,
            postProcessingScripts: postProcessingScripts,
            noteExport: noteExport,
            language: resolvedLanguage,
            languageRepair: LanguageRepair.Options(isEnabled: repairLanguageDrift))
    }
}
