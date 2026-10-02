import AVFoundation
import CoreML
import Foundation
import FluidAudio

/// Moteur de transcription Parakeet TDT (NVIDIA, CC-BY-4.0) exécuté en CoreML sur le
/// Neural Engine. Choix par défaut en français : ponctuation et majuscules natives,
/// horodatage au mot, et très peu d'hallucinations sur les silences.
///
/// Les fichiers longs sont traités en flux depuis le disque : la mémoire reste constante
/// quelle que soit la durée.
public actor ParakeetEngine: TranscriptionEngine {

    public nonisolated let identifier: String
    public nonisolated let displayName: String

    private let version: AsrModelVersion
    private let modelsDirectory: URL?
    /// SET-05 · Unités de calcul imposées (Neural Engine, GPU, processeur), nil pour laisser
    /// le moteur choisir.
    private let computeUnits: MLComputeUnits?
    /// Modèles chargés une fois, partagés par les deux gestionnaires ci-dessous.
    private var models: AsrModels?
    private var loading: Task<AsrModels, Error>?
    /// Gestionnaire des fichiers entiers, qui publie l'avancement des longues transcriptions.
    private var manager: AsrManager?
    /// Gestionnaire des extraits : reprise de langue et texte en direct. Distinct du
    /// précédent, il partage ses modèles sans partager son flux d'avancement, qui n'accepte
    /// qu'une transcription à la fois : un même moteur peut ainsi servir la file et la
    /// fenêtre d'enregistrement sans charger une seconde copie des modèles.
    private var excerptManager: AsrManager?

    public init(
        modelId: String = "parakeet-tdt-0.6b-v3", modelsDirectory: URL? = nil,
        computeUnits: MLComputeUnits? = nil
    ) {
        self.version = Self.version(for: modelId)
        self.modelsDirectory = modelsDirectory
        self.computeUnits = computeUnits
        self.identifier = modelId
        self.displayName = Self.displayName(for: self.version)
    }

    static func version(for modelId: String) -> AsrModelVersion {
        switch modelId {
        case "parakeet-tdt-0.6b-v2": return .v2
        case "parakeet-tdt-ctc-110m": return .tdtCtc110m
        case "parakeet-tdt-0.6b-ja": return .tdtJa
        default: return .v3
        }
    }

    static func displayName(for version: AsrModelVersion) -> String {
        switch version {
        case .v3: return "Parakeet TDT 0.6B v3"
        case .v2: return "Parakeet TDT 0.6B v2"
        case .tdtCtc110m: return "Parakeet TDT-CTC 110M"
        case .tdtJa:
            return NSLocalizedString(
                "model.parakeetJa.name", bundle: .module,
                value: "Parakeet TDT 0.6B (Japanese)", comment: "")
        }
    }

    public var isPrepared: Bool { models != nil }

    /// Le modèle choisi, lu dans le catalogue quand aucun dossier n'est imposé. Un identifiant
    /// que le catalogue ne connaît pas ne demande rien : sa préparation échouera en le nommant.
    public nonisolated var requiredModels: [ModelDescriptor] {
        guard modelsDirectory == nil,
            let descriptor = try? ModelCatalog.transcriptionDescriptor(id: identifier)
        else { return [] }
        return [descriptor]
    }

    public func prepare() async throws {
        _ = try await fileManager()
    }

    private func loadedModels() async throws -> AsrModels {
        if let models { return models }
        let task: Task<AsrModels, Error>
        if let loading {
            task = loading
        } else {
            let directory = modelsDirectory
            let units = computeUnits
            let version = self.version
            let identifier = self.identifier
            task = Task {
                // Sans dossier imposé, le modèle est lu là où le catalogue le range, résolu au
                // chargement, et installé s'il manque quand l'utilisateur l'a permis.
                let resolved = try await ModelCatalog.transcriptionModelDirectory(
                    forModel: identifier, explicitDirectory: directory)
                var configuration: MLModelConfiguration?
                if let units {
                    let custom = AsrModels.defaultConfiguration()
                    custom.computeUnits = units
                    configuration = custom
                }
                return try await AsrModels.downloadAndLoad(
                    to: resolved, configuration: configuration, version: version)
            }
            loading = task
        }
        do {
            let loaded = try await task.value
            models = loaded
            loading = nil
            return loaded
        } catch {
            loading = nil
            // Un modèle absent se dit par son nom, avec le remède, et non par le message
            // technique de FluidAudio.
            throw ModelCatalog.engineLoadError(error, modelId: identifier, displayName: displayName)
        }
    }

    private func fileManager() async throws -> AsrManager {
        if let manager { return manager }
        let models = try await loadedModels()
        if let manager { return manager }
        let created = AsrManager(config: .default, models: models)
        manager = created
        return created
    }

    private func samplesManager() async throws -> AsrManager {
        if let excerptManager { return excerptManager }
        let models = try await loadedModels()
        if let excerptManager { return excerptManager }
        let created = AsrManager(config: .default, models: models)
        excerptManager = created
        return created
    }

    // MARK: - Indice de langue

    /// Indice de langue transmis au décodeur pour la transcription d'un fichier entier : la
    /// langue imposée, français compris.
    ///
    /// Pour le français, FluidAudio n'en fait qu'une chose : une liste de blocage de mots
    /// anglais, réglée par l'amont contre la bascule vers l'anglais de la parole spontanée.
    /// Elle a un coût, mesuré sur un fichier bilingue lu (trois minutes de français, une
    /// d'anglais, trois de français) avec le français imposé : 38,5 % de mots erronés sur
    /// l'anglais contre 4,6 % sans indice, et « ayant pour but » rendu « ayant pour bu », le
    /// mot « but » étant sur la liste. Retirer l'indice supprimait ce coût, mais ce qu'il
    /// protège, un enregistrement français spontané, n'a pas pu être remesuré sans lui : le
    /// podcast de 28 minutes qui chiffrait la dérive à 11,0 % de texte anglais, ramenée à
    /// 1,8 % avec la langue imposée et la reprise, n'a pas pu être retraité pour cette
    /// vérification. Dans le doute, l'indice reste transmis : le défaut connu touche un fichier bilingue auquel on
    /// impose une seule langue, la dérive toucherait l'usage principal. En détection
    /// automatique, aucune langue n'est imposée et le décodeur n'en reçoit aucune.
    static func fileDecoderHint(for language: String?) -> Language? {
        language.flatMap { Language(rawValue: $0) }
    }

    /// Indice pour un extrait : toujours transmis, l'extrait étant soit un passage déjà jugé
    /// dérivé, soit un fragment trop court pour que le modèle trouve seul sa langue.
    static func excerptDecoderHint(for language: String?) -> Language? {
        language.flatMap { Language(rawValue: $0) }
    }

    // MARK: - Transcription

    /// Marge de silence ajoutée autour d'un audio court. Mesuré sur un extrait anglais de
    /// 3,5 s coupé sans silence autour : aucun mot, alors que le même audio entouré d'une
    /// seconde de silence rendait sa phrase.
    ///
    /// Elle ne s'applique pas à tout : ajoutée d'office aux énoncés FLEURS de moins de 13 s,
    /// elle faisait passer leurs erreurs de 425 à 432. Un fichier entier n'y a donc droit
    /// qu'en second essai, quand la transcription ordinaire n'a rendu aucun mot ; un extrait de
    /// la reprise de langue y a droit d'emblée, un passage repris par ce moyen passant de 10
    /// à 2 mots erronés sur le fichier bilingue mesuré.
    static let shortAudioPadding: Double = 1.0

    /// Audio assez court pour tenir, marge comprise, dans une seule fenêtre du modèle.
    static func needsPadding(sampleCount: Int) -> Bool {
        sampleCount > 0
            && sampleCount + 2 * Int(shortAudioPadding * AudioNormalizer.targetSampleRate)
                <= ASRConstants.maxModelSamples
    }

    /// Entoure l'audio de silence.
    static func padded(_ samples: [Float]) -> [Float] {
        let margin = [Float](
            repeating: 0, count: Int(shortAudioPadding * AudioNormalizer.targetSampleRate))
        return margin + samples + margin
    }

    /// Ramène les mots d'un audio entouré de silence sur la timeline d'origine.
    static func unpadded(_ words: [TranscribedWord], duration: Double) -> [TranscribedWord] {
        words.map { word in
            var word = word
            word.start = min(max(0, word.start - shortAudioPadding), duration)
            word.end = min(max(word.start, word.end - shortAudioPadding), duration)
            return word
        }
    }

    public func transcribe(
        audioURL: URL,
        language: String?,
        progress: @Sendable @escaping (Double) -> Void
    ) async throws -> TranscriptionOutput {
        let manager = try await fileManager()

        // Le flux de progression n'est émis qu'au-delà d'une quinzaine de secondes d'audio.
        let stream = await manager.transcriptionProgressStream
        let watcher = Task {
            for try await value in stream { progress(min(0.99, value)) }
        }
        defer { watcher.cancel() }

        do {
            let layers = await manager.decoderLayerCount
            var decoderState = TdtDecoderState.make(decoderLayers: layers)
            let hint = Self.fileDecoderHint(for: language)
            var result = try await manager.transcribe(
                audioURL, decoderState: &decoderState, language: hint)
            var words = Self.mergeTokensIntoWords(result.tokenTimings ?? [])
            // Un audio court coupé sans silence autour peut ne rendre aucun mot : second
            // essai, entouré de silence.
            if words.isEmpty, Self.needsPadding(sampleCount: Self.sampleCount(of: audioURL)),
                let samples = try? AudioNormalizer.loadSamples(audioURL), !samples.isEmpty
            {
                var retryState = TdtDecoderState.make(decoderLayers: layers)
                result = try await manager.transcribe(
                    Self.padded(samples), decoderState: &retryState, language: hint)
                words = Self.unpadded(
                    Self.mergeTokensIntoWords(result.tokenTimings ?? []),
                    duration: Double(samples.count) / AudioNormalizer.targetSampleRate)
            }
            progress(1.0)

            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return TranscriptionOutput(
                text: text,
                words: words,
                language: language ?? LanguageDetector.detect(in: text),
                confidence: Double(result.confidence))
        } catch {
            throw TranscriberError.engineFailure("\(displayName): \(error.localizedDescription)")
        }
    }

    /// Nombre d'échantillons du fichier ramené à 16 kHz, la cadence du modèle.
    private static func sampleCount(of url: URL) -> Int {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else {
            return 0
        }
        return Int(Double(file.length) * AudioNormalizer.targetSampleRate / file.fileFormat.sampleRate)
    }

    /// Transcription d'un tampon en mémoire, utilisée par l'affichage en direct. Sans marge
    /// de silence : le flux est continu, et deux secondes de plus par tranche ralentiraient
    /// l'affichage sans gain mesuré.
    public func transcribe(samples: [Float]) async throws -> String {
        try await decode(samples: samples, language: nil, padding: false).text
    }

    /// Re-transcrit un extrait isolé, avec ses horodatages, sur un état de décodeur neuf.
    public func transcribeExcerpt(samples: [Float], language: String?) async throws
        -> TranscriptionOutput
    {
        try await decode(
            samples: samples, language: language,
            padding: Self.needsPadding(sampleCount: samples.count))
    }

    private func decode(samples: [Float], language: String?, padding pad: Bool) async throws
        -> TranscriptionOutput
    {
        let manager = try await samplesManager()
        let layers = await manager.decoderLayerCount
        var decoderState = TdtDecoderState.make(decoderLayers: layers)
        let hint = Self.excerptDecoderHint(for: language)
        let duration = Double(samples.count) / AudioNormalizer.targetSampleRate
        let result = try await manager.transcribe(
            pad ? Self.padded(samples) : samples, decoderState: &decoderState, language: hint)
        let tokens = Self.mergeTokensIntoWords(result.tokenTimings ?? [])
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionOutput(
            text: text,
            words: pad ? Self.unpadded(tokens, duration: duration) : tokens,
            language: language,
            confidence: Double(result.confidence))
    }

    public func release() async {
        loading?.cancel()
        loading = nil
        // Les gestionnaires quittent l'acteur avant leur nettoyage : l'acteur est réentrant
        // pendant ces attentes, et un appel arrivé entre-temps reprenait sinon un gestionnaire
        // en cours de démontage au lieu d'en construire un neuf.
        let released = [manager, excerptManager].compactMap { $0 }
        manager = nil
        excerptManager = nil
        models = nil
        for item in released { await item.cleanup() }
    }

    // MARK: - Regroupement des sous-mots

    /// Les modèles SentencePiece produisent des morceaux de mots ; un nouveau mot commence
    /// sur un jeton préfixé d'une espace.
    static func mergeTokensIntoWords(_ timings: [TokenTiming]) -> [TranscribedWord] {
        guard !timings.isEmpty else { return [] }
        var words: [TranscribedWord] = []
        var current = ""
        var start: Double?
        var end: Double = 0
        var confidences: [Double] = []

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let s = start else { return }
            let mean = confidences.isEmpty ? 1 : confidences.reduce(0, +) / Double(confidences.count)
            words.append(TranscribedWord(text: trimmed, start: s, end: end, confidence: mean))
        }

        for timing in timings {
            let token = timing.token
            if token.hasPrefix(" ") || token.hasPrefix("\n") || token.hasPrefix("\t") {
                flush()
                current = token.trimmingCharacters(in: .whitespacesAndNewlines)
                start = timing.startTime
                end = timing.endTime
                confidences = [Double(timing.confidence)]
            } else {
                if start == nil { start = timing.startTime }
                current += token
                end = timing.endTime
                confidences.append(Double(timing.confidence))
            }
        }
        flush()
        return words
    }
}
