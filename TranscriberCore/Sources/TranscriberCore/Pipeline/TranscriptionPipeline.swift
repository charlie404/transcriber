import Foundation
import GRDB

/// Options d'un traitement, résolues par fichier (ASR-01, DIA-02, DIA-03).
public struct ProcessingOptions: Sendable, Hashable, Codable {
    public var asrModelId: String
    public var diarization: DiarizationOptions
    public var merge: TranscriptMerger.Options
    public var postProcessing: TextPostProcessor.Options
    /// Reprend au dernier point de reprise valide plutôt que tout refaire (IMP-12).
    public var resume: Bool
    /// Rattache automatiquement les locuteurs aux personnes connues (VOX-02).
    public var identifySpeakers: Bool
    /// Ressemblance minimale pour rattacher un locuteur à une personne connue.
    ///
    /// Le réglage existait à l'écran mais s'arrêtait à l'application : le traitement
    /// reconstruisait la bibliothèque de voix avec la valeur par défaut, et déplacer le
    /// curseur ne changeait donc rien à l'endroit où il compte le plus.
    public var voiceSimilarityThreshold: Float
    /// Retire les silences avant la transcription (PRE-02). Les horodatages restent
    /// exprimés sur la timeline d'origine.
    public var removeSilences: Bool
    /// Mise à niveau du volume et réduction de bruit (PRE-03, PRE-04).
    public var enhancement: AudioEnhancement.Options
    /// Scripts déclenchés en fin de traitement (AUT-05).
    public var postProcessingScripts: [PostProcessingScript]
    /// Export automatique vers un dossier de notes, éteint par défaut.
    public var noteExport: NoteExporter.Settings
    /// Langue imposée par l'utilisateur (code ISO). nil laisse le moteur décider.
    ///
    /// C'est une consigne, distincte de `Recording.language` qui est un résultat.
    public var language: String?
    /// Reprise des passages ayant dérivé dans une autre langue.
    public var languageRepair: LanguageRepair.Options

    public static let `default` = ProcessingOptions()

    public init(
        asrModelId: String = "parakeet-tdt-0.6b-v3",
        diarization: DiarizationOptions = .default,
        merge: TranscriptMerger.Options = .default,
        postProcessing: TextPostProcessor.Options = .default,
        resume: Bool = true,
        identifySpeakers: Bool = true,
        voiceSimilarityThreshold: Float = 0.6,
        removeSilences: Bool = false,
        enhancement: AudioEnhancement.Options = .default,
        postProcessingScripts: [PostProcessingScript] = [],
        noteExport: NoteExporter.Settings = .default,
        language: String? = nil,
        languageRepair: LanguageRepair.Options = .default
    ) {
        self.asrModelId = asrModelId
        self.diarization = diarization
        self.merge = merge
        self.postProcessing = postProcessing
        self.resume = resume
        self.identifySpeakers = identifySpeakers
        self.voiceSimilarityThreshold = voiceSimilarityThreshold
        self.removeSilences = removeSilences
        self.enhancement = enhancement
        self.postProcessingScripts = postProcessingScripts
        self.noteExport = noteExport
        self.language = language
        self.languageRepair = languageRepair
    }
}

/// Progression détaillée par étape (UI-02).
public struct PipelineProgress: Sendable, Hashable {
    public enum Step: String, Sendable, CaseIterable {
        case preparing
        case extracting
        case diarizing
        case transcribing
        case merging
        case finishing

        /// Part de l'étape dans la durée totale, calée sur les mesures réelles.
        var weight: Double {
            switch self {
            case .preparing: return 0.02
            case .extracting: return 0.10
            case .diarizing: return 0.33
            case .transcribing: return 0.48
            case .merging: return 0.05
            case .finishing: return 0.02
            }
        }

        var startOffset: Double {
            Step.allCases.prefix(while: { $0 != self }).reduce(0) { $0 + $1.weight }
        }
    }

    public let step: Step
    public let stepFraction: Double
    public let overall: Double
    /// Temps restant estimé, en secondes (UI-04).
    public let estimatedRemaining: Double?
    /// Anomalie survenue sans remettre en cause la transcription, par exemple un export
    /// automatique qui n'a pas pu écrire. Distincte de `Recording.errorMessage`, qui dit
    /// que le traitement lui-même a échoué.
    public let warning: String?

    public init(
        step: Step, stepFraction: Double, estimatedRemaining: Double? = nil,
        warning: String? = nil
    ) {
        self.step = step
        self.stepFraction = min(max(stepFraction, 0), 1)
        self.overall = min(1, step.startOffset + step.weight * min(max(stepFraction, 0), 1))
        self.estimatedRemaining = estimatedRemaining
        self.warning = warning
    }
}

/// Orchestration complète : extraction, diarisation, transcription, fusion, persistance.
///
/// Chaque étape écrit un point de reprise : tuer l'application en plein traitement puis la
/// relancer ne corrompt rien et permet de reprendre là où on s'était arrêté.
public actor TranscriptionPipeline {

    private let logger = PipelineLogger()
    private let store: LibraryStore
    private let workspace: Workspace
    private let transcriptionEngine: any TranscriptionEngine
    private let diarizationEngine: any DiarizationEngine

    public init(
        store: LibraryStore,
        workspace: Workspace,
        transcriptionEngine: any TranscriptionEngine,
        diarizationEngine: any DiarizationEngine
    ) {
        self.store = store
        self.workspace = workspace
        self.transcriptionEngine = transcriptionEngine
        self.diarizationEngine = diarizationEngine
    }

    public func process(
        recordingId: Int64,
        options: ProcessingOptions = .default,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws {
        guard var recording = try store.recording(id: recordingId) else {
            throw TranscriberError.notFound(
                String(
                    format: NSLocalizedString(
                        "pipeline.recordingNotFound", bundle: .module, value: "recording %lld",
                        comment: ""), recordingId))
        }

        // Le Mac doit rester éveillé le temps du traitement : la veille suit l'extinction
        // de l'écran, et une file lancée le soir se retrouvait interrompue au matin.
        let activity = ActivityGuard.hold(.processing)
        defer { activity.release() }

        let startedAt = Date()
        recording.status = .processing
        recording.errorMessage = nil
        recording.asrModel = transcriptionEngine.identifier
        recording.diarizationModel = diarizationEngine.identifier
        // La copie de travail sert aux lectures de tout le traitement, jamais aux écritures :
        // l'utilisateur continue de modifier la même ligne pendant ce temps.
        try store.updateProcessingState(
            recordingId: recordingId, status: .processing, asrModel: transcriptionEngine.identifier,
            diarizationModel: diarizationEngine.identifier, errorMessage: .some(nil))

        do {
            progress(PipelineProgress(step: .preparing, stepFraction: 0))

            // --- 1 et 2 · Démultiplexage et normalisation ------------------------------
            let normalized = try await normalizeStep(
                recording: &recording, options: options, progress: progress)
            try Task.checkCancellation()

            let estimator = DurationEstimator(
                mediaDuration: recording.duration, startedAt: startedAt)

            // --- 3 · Diarisation -------------------------------------------------------
            let diarized = try await diarizeStep(
                recording: &recording, audioURL: normalized, options: options,
                estimator: estimator, progress: progress)
            try Task.checkCancellation()

            // --- 5 · Transcription -----------------------------------------------------
            let transcription = try await transcribeStep(
                recording: &recording, audioURL: normalized, options: options,
                estimator: estimator, progress: progress)
            try Task.checkCancellation()

            // --- 6 · Fusion et post-traitement -----------------------------------------
            progress(PipelineProgress(step: .merging, stepFraction: 0.1))
            // Les hesitations retirees dependent de la langue. Le texte fusionne n'existe pas
            // encore ici : la reference ne peut donc etre que la consigne de l'utilisateur,
            // sinon la langue detectee par le moteur. Sans consigne, elle peut differer de
            // `referenceLanguage` calcule plus bas, qui repose sur une mesure globale du texte
            // fusionne, impossible avant la fusion.
            let fillerLanguage = options.language ?? transcription.language
            let processedWords = TextPostProcessor.apply(
                options.postProcessing, to: transcription.words, language: fillerLanguage)
            var merged = TranscriptMerger.merge(
                words: processedWords, diarization: diarized, options: options.merge)
            progress(PipelineProgress(step: .merging, stepFraction: 0.5))

            // Reparation des passages ayant derive dans une autre langue : ils sont
            // re-transcrits seuls, hors du contexte qui a produit l'erreur.
            // Sans consigne explicite, la langue de reference est celle qui domine le
            // texte produit, mesuree sur l'ensemble des segments. La detection du moteur
            // ne porte que sur le debut du fichier : une derive precoce ferait adopter la
            // langue de derive comme reference, et la reprise aggraverait le probleme.
            let referenceLanguage = options.language ?? LanguageRepair.dominantLanguage(of: merged)

            let beforeRepair = merged
            let repair = try await LanguageRepair.repair(
                segments: merged,
                audioURL: normalized,
                engine: transcriptionEngine,
                expectedLanguage: referenceLanguage,
                options: options.languageRepair,
                progress: { value in
                    progress(
                        PipelineProgress(step: .merging, stepFraction: 0.5 + value * 0.4))
                })
            merged = repair.segments
            // Les passages repris sortent bruts du moteur : sans ce second passage ils
            // échapperaient au lexique et au retrait des hésitations appliqués plus haut, au
            // milieu d'un document qui, lui, en a été nettoyé. La langue est celle dans
            // laquelle la reprise a re-transcrit, jamais `fillerLanguage`. Seuls les segments
            // réellement remplacés sont repris : les règles de remplacement ne sont pas
            // idempotentes, les rejouer sur les autres les appliquerait deux fois.
            if !options.postProcessing.isIdentity, let language = referenceLanguage,
                beforeRepair.count == merged.count
            {
                for index in merged.indices where merged[index] != beforeRepair[index] {
                    let processed = TextPostProcessor.apply(
                        options.postProcessing, to: merged[index].words, language: language)
                    // La fusion écarte déjà tout segment sans texte : plutôt que d'en
                    // persister un, on garde la reprise telle quelle.
                    guard !processed.isEmpty else { continue }
                    merged[index].words = processed
                    merged[index].text = TranscriptMerger.joinWords(processed)
                    merged[index].averageConfidence =
                        processed.reduce(0) { $0 + $1.confidence } / Double(processed.count)
                }
            }
            if let reason = repair.outcome.abandonedReason {
                logger.warning("reprise de langue abandonnee : \(reason)")
            } else if repair.outcome.suspected > 0 {
                // Le nombre de passages gardes compte autant que celui des passages repris :
                // une reprise qui n'aboutit jamais doit se voir.
                logger.warning(
                    "langue reprise sur \(repair.outcome.repaired) passage(s) de \(repair.outcome.suspected) suspect(s), \(repair.outcome.kept) garde(s)")
            }
            progress(PipelineProgress(step: .merging, stepFraction: 0.9))

            try persist(
                recordingId: recordingId, merged: merged, diarization: diarized,
                language: transcription.language, recording: &recording)
            progress(PipelineProgress(step: .merging, stepFraction: 1))

            // --- Bibliothèque de voix ---------------------------------------------------
            progress(PipelineProgress(step: .finishing, stepFraction: 0.3))
            if options.identifySpeakers {
                let library = VoiceLibrary(
                    store: store, similarityThreshold: options.voiceSimilarityThreshold)
                _ = try? library.identifySpeakers(recordingId: recordingId)
            }

            recording.status = .done
            recording.stage = .completed
            try store.updateProcessingState(
                recordingId: recordingId, status: .done, stage: .completed)
            try? store.clearCheckpoints(recordingId: recordingId)

            // Export automatique vers le dossier de notes, avant les scripts pour qu'un
            // script puisse travailler sur le fichier produit. Un échec d'écriture est
            // signalé sur l'enregistrement plutôt que perdu dans le journal : sans cela,
            // un coffre déplacé ou un disque plein resterait invisible jusqu'au moment où
            // l'utilisateur cherche une note qui n'a jamais été écrite.
            if options.noteExport.isEnabled,
                let document = try? store.loadDocument(recordingId: recordingId)
            {
                do {
                    let written = try NoteExporter().write(
                        document, settings: options.noteExport,
                        previousPath: recording.exportedNotePath)
                    try? store.updateExportedNotePath(recordingId: recordingId, path: written.path)
                } catch {
                    // L'échec est rapporté à l'appelant par la progression, jamais écrit
                    // dans `errorMessage` : cette colonne dit que la transcription a
                    // échoué, et la remplir ici ferait passer un fichier transcrit avec
                    // succès pour un fichier en erreur dans toute la bibliothèque.
                    logger.warning("export de note : \(error.localizedDescription)")
                    progress(
                        PipelineProgress(
                            step: .finishing, stepFraction: 0.9,
                            warning: error.localizedDescription))
                }
            }

            // AUT-05 : les scripts de l'utilisateur s'exécutent en dernier, et leur échec
            // ne remet jamais en cause la transcription qui vient d'aboutir.
            if !options.postProcessingScripts.isEmpty,
                let document = try? store.loadDocument(recordingId: recordingId)
            {
                let outcomes = await ScriptRunner().run(
                    options.postProcessingScripts, for: document, workspace: workspace)
                for outcome in outcomes where !outcome.succeeded {
                    logger.warning(
                        "script \(outcome.script.name) : \(outcome.errorOutput)")
                }
            }

            progress(PipelineProgress(step: .finishing, stepFraction: 1, estimatedRemaining: 0))
        } catch is CancellationError {
            recording.status = .cancelled
            try? store.updateProcessingState(recordingId: recordingId, status: .cancelled)
            throw TranscriberError.cancelled
        } catch {
            recording.status = .failed
            recording.errorMessage = error.localizedDescription
            try? store.updateProcessingState(
                recordingId: recordingId, status: .failed,
                errorMessage: .some(error.localizedDescription))
            throw error
        }
    }

    /// DIA-14 · Relance la diarisation seule et réattribue les mots déjà transcrits.
    public func rediarize(
        recordingId: Int64,
        options: ProcessingOptions,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws {
        guard var recording = try store.recording(id: recordingId),
            let audioPath = recording.normalizedAudioPath
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "pipeline.normalizedAudioMissing", bundle: .module,
                    value: "The normalized audio was deleted. Import the file again.", comment: ""))
        }
        let audioURL = URL(fileURLWithPath: audioPath)
        let activity = ActivityGuard.hold(.processing)
        defer { activity.release() }
        recording.status = .processing
        try store.updateProcessingState(recordingId: recordingId, status: .processing)

        do {
            let diarized = try await diarizationEngine.diarize(
                audioURL: audioURL, options: options.diarization,
                progress: { value in
                    progress(PipelineProgress(step: .diarizing, stepFraction: value))
                })

            // On récupère les mots déjà transcrits pour les réattribuer sans refaire l'ASR.
            let document = try store.loadDocument(recordingId: recordingId)
            let words: [TranscribedWord] = (document?.segments ?? [])
                .compactMap(\.id)
                .flatMap { document?.words[$0] ?? [] }
                .sorted { $0.start < $1.start }
                .map {
                    TranscribedWord(
                        text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
                }

            progress(PipelineProgress(step: .merging, stepFraction: 0.5))
            let merged = TranscriptMerger.merge(
                words: words, diarization: diarized, options: options.merge)
            try persist(
                recordingId: recordingId, merged: merged, diarization: diarized,
                language: recording.language, recording: &recording)
            if options.identifySpeakers {
                _ = try? VoiceLibrary(
                    store: store, similarityThreshold: options.voiceSimilarityThreshold
                ).identifySpeakers(recordingId: recordingId)
            }
            recording.status = .done
            recording.stage = .completed
            try store.updateProcessingState(
                recordingId: recordingId, status: .done, stage: .completed)
            progress(PipelineProgress(step: .finishing, stepFraction: 1, estimatedRemaining: 0))
        } catch {
            recording.status = .failed
            recording.errorMessage = error.localizedDescription
            try? store.updateProcessingState(
                recordingId: recordingId, status: .failed,
                errorMessage: .some(error.localizedDescription))
            throw error
        }
    }

    // MARK: - Points de reprise

    /// Un point de reprise porte les paramètres qui l'ont produit.
    ///
    /// Sans eux, changer un réglage puis relancer un traitement interrompu rendrait le
    /// cache tel quel : le nouveau réglage n'aurait aucun effet, et rien ne le signalerait.
    /// Un ancien payload échoue au décodage, l'étape est alors refaite : la dégradation va
    /// dans le bon sens et aucune migration de base n'est nécessaire.
    private struct NormalizationCheckpoint: Codable {
        var channelMode: ChannelMode
        var enhancement: AudioEnhancement.Options
    }

    private struct DiarizationCheckpoint: Codable {
        /// Options résolues, celles réellement passées au moteur.
        var options: DiarizationOptions
        /// Le mode de canaux commande la diarisation par voie, et reste modifiable après coup.
        var channelMode: ChannelMode
        var segments: [DiarizedSegment]
    }

    // MARK: - Étapes

    private func normalizeStep(
        recording: inout Recording,
        options: ProcessingOptions,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> URL {
        guard let recordingId = recording.id else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "pipeline.recordingIdentifier", bundle: .module, value: "recording identifier",
                    comment: ""))
        }
        let directory = workspace.directory(forRecording: recordingId)
        let destination = directory.appendingPathComponent("audio-16k.wav")

        // Faute de point de reprise (traitement antérieur à cette écriture, ou déjà mené à
        // son terme), on garde l'audio en place : sans indice de changement, mieux vaut ne
        // pas refaire une extraction qui peut durer des minutes.
        let previous = (try? store.checkpoint(recordingId: recordingId, stage: .normalized))
            .flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(NormalizationCheckpoint.self, from: $0) }
        let inputsChanged =
            previous.map {
                $0.channelMode != recording.channelMode || $0.enhancement != options.enhancement
            } ?? false

        if options.resume, !inputsChanged, let existing = recording.normalizedAudioPath,
            FileManager.default.fileExists(atPath: existing)
        {
            progress(PipelineProgress(step: .extracting, stepFraction: 1))
            return URL(fileURLWithPath: existing)
        }
        if inputsChanged {
            // La diarisation et la transcription en cache décrivent un audio qui n'existe plus.
            try? store.clearCheckpoint(recordingId: recordingId, stage: .diarized)
            try? store.clearCheckpoint(recordingId: recordingId, stage: .transcribed)
        }

        progress(PipelineProgress(step: .preparing, stepFraction: 0.5))
        let info = try await MediaInspector.inspect(recording.sourceURL)
        progress(PipelineProgress(step: .extracting, stepFraction: 0))

        let normalized = try await AudioNormalizer.normalize(
            source: recording.sourceURL, info: info, trackIndex: recording.audioTrackIndex,
            destination: destination,
            // Sources séparées : on garde les canaux pour diariser chaque voie à part.
            preserveChannels: recording.channelMode == .separatedSources,
            progress: { value in
                progress(PipelineProgress(step: .extracting, stepFraction: value))
            })

        recording.duration = normalized.duration
        var produced = normalized.url

        // PRE-03 et PRE-04 : le traitement s'applique sur l'audio normalisé, jamais sur la
        // source, qui reste intacte.
        if !options.enhancement.isIdentity, normalized.url.pathExtension == "wav" {
            let enhanced = directory.appendingPathComponent("audio-16k-traite.wav")
            if let result = try? AudioEnhancement.process(
                audioURL: normalized.url, destination: enhanced, options: options.enhancement)
            {
                produced = result
                // Le chemin des crêtes se déduit du nom de l'audio : un dérivé promu audio de
                // référence doit écrire les siennes, sinon la timeline cherche un fichier qui
                // n'existe pas et n'affiche plus aucune forme d'onde.
                let peaks = result.deletingPathExtension().appendingPathExtension("peaks")
                if !FileManager.default.fileExists(atPath: peaks.path),
                    let values = try? AudioNormalizer.computeWaveform(
                        fileURL: result, buckets: AudioNormalizer.waveformBuckets),
                    !values.isEmpty
                {
                    try? VectorCodec.encode(values).write(to: peaks)
                }
            }
        }

        if let data = try? JSONEncoder().encode(
            NormalizationCheckpoint(
                channelMode: recording.channelMode, enhancement: options.enhancement))
        {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .normalized, payload: data)
        }
        recording.normalizedAudioPath = produced.path
        recording.stage = .normalized
        try store.updateProcessingState(
            recordingId: recordingId, stage: .normalized, duration: normalized.duration,
            normalizedAudioPath: .some(produced.path))
        return produced
    }

    private func diarizeStep(
        recording: inout Recording,
        audioURL: URL,
        options: ProcessingOptions,
        estimator: DurationEstimator,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> [DiarizedSegment] {
        guard let recordingId = recording.id else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "pipeline.recordingIdentifier", bundle: .module, value: "recording identifier",
                    comment: ""))
        }

        // Les réglages ont pu changer depuis le lancement : la copie de travail date de là,
        // et c'est aux paramètres effectifs que le point de reprise doit être confronté.
        let current = (try? store.recording(id: recordingId)) ?? recording
        var diarizationOptions = options.diarization
        if let forced = current.forcedSpeakerCount, forced > 0 {
            diarizationOptions.numberOfSpeakers = forced
        }
        if let threshold = current.clusteringThreshold {
            diarizationOptions.clusteringThreshold = threshold
        }
        let channelMode = current.channelMode

        if options.resume, let data = try? store.checkpoint(recordingId: recordingId, stage: .diarized),
            let cached = try? JSONDecoder().decode(DiarizationCheckpoint.self, from: data),
            cached.options == diarizationOptions, cached.channelMode == channelMode
        {
            progress(PipelineProgress(step: .diarizing, stepFraction: 1))
            return cached.segments
        }

        let channelCount = AudioNormalizer.channelCount(of: audioURL)
        let segments: [DiarizedSegment]

        if channelMode == .separatedSources, channelCount > 1 {
            // DIA-13 · Chaque canal porte une source distincte : on les diarise séparément
            // pour que la diaphonie entre voies ne fusionne pas deux personnes.
            segments = try await diarizeByChannel(
                audioURL: audioURL, channelCount: channelCount, options: diarizationOptions,
                directory: audioURL.deletingLastPathComponent(), estimator: estimator,
                progress: progress)
        } else {
            segments = try await diarizationEngine.diarize(
                audioURL: audioURL, options: diarizationOptions,
                progress: { value in
                    progress(
                        PipelineProgress(
                            step: .diarizing, stepFraction: value,
                            estimatedRemaining: estimator.remaining(step: .diarizing, fraction: value)))
                })
        }

        if let data = try? JSONEncoder().encode(
            DiarizationCheckpoint(
                options: diarizationOptions, channelMode: channelMode, segments: segments))
        {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .diarized, payload: data)
        }
        recording.stage = .diarized
        try store.updateProcessingState(recordingId: recordingId, stage: .diarized)
        return segments
    }

    /// Diarise chaque canal séparément, puis réunit les tours de parole sur une même
    /// timeline en distinguant les voies.
    private func diarizeByChannel(
        audioURL: URL,
        channelCount: Int,
        options: DiarizationOptions,
        directory: URL,
        estimator: DurationEstimator,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> [DiarizedSegment] {
        var all: [DiarizedSegment] = []
        for channel in 0..<channelCount {
            try Task.checkCancellation()
            let channelURL = directory.appendingPathComponent("channel-\(channel).wav")
            _ = try AudioNormalizer.extractChannel(channel, from: audioURL, to: channelURL)
            let prefix = ChannelNaming.label(forChannel: channel, of: channelCount)
            let base = Double(channel) / Double(channelCount)
            let span = 1.0 / Double(channelCount)

            let channelSegments = try await diarizationEngine.diarize(
                audioURL: channelURL, options: options,
                progress: { value in
                    progress(
                        PipelineProgress(
                            step: .diarizing, stepFraction: base + span * value,
                            estimatedRemaining: estimator.remaining(
                                step: .diarizing, fraction: base + span * value)))
                })
            all.append(
                contentsOf: channelSegments.map {
                    DiarizedSegment(
                        speakerLabel: "\(prefix) · \($0.speakerLabel)",
                        start: $0.start, end: $0.end, quality: $0.quality,
                        embedding: $0.embedding)
                })
            try? FileManager.default.removeItem(at: channelURL)
        }
        return all.sorted { $0.start < $1.start }
    }

    private func transcribeStep(
        recording: inout Recording,
        audioURL: URL,
        options: ProcessingOptions,
        estimator: DurationEstimator,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> TranscriptionOutput {
        guard let recordingId = recording.id else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "pipeline.recordingIdentifier", bundle: .module, value: "recording identifier",
                    comment: ""))
        }

        // La consigne de l'utilisateur prime sur la langue detectee lors d'un passage
        // anterieur : `recording.language` est un resultat, pas une instruction.
        let resolvedLanguage = options.language ?? recording.language

        if options.resume,
            let data = try? store.checkpoint(recordingId: recordingId, stage: .transcribed),
            let cached = try? JSONDecoder().decode(TranscriptionOutput.self, from: data),
            // Changer de langue doit refaire la transcription, sinon l'utilisateur
            // recevrait le resultat errone qu'il cherche justement a corriger.
            resolvedLanguage == nil || cached.language == resolvedLanguage
        {
            progress(PipelineProgress(step: .transcribing, stepFraction: 1))
            return cached
        }

        // PRE-02 · Retrait des silences : on transcrit un audio compacté puis on replace
        // les horodatages sur la timeline d'origine.
        var transcriptionURL = audioURL
        var timeline: SpeechTimeline?
        if options.removeSilences {
            let compacted = audioURL.deletingLastPathComponent()
                .appendingPathComponent("audio-speech.wav")
            if let result = try? await SpeechCompactor.compact(
                audioURL: audioURL, destination: compacted)
            {
                transcriptionURL = compacted
                timeline = result
            }
        }

        var output = try await transcriptionEngine.transcribe(
            audioURL: transcriptionURL,
            language: resolvedLanguage,
            progress: { value in
                progress(
                    PipelineProgress(
                        step: .transcribing, stepFraction: value,
                        estimatedRemaining: estimator.remaining(
                            step: .transcribing, fraction: value)))
            })

        if let timeline {
            output = TranscriptionOutput(
                text: output.text, words: timeline.remap(output.words),
                language: output.language, confidence: output.confidence)
        }

        if let data = try? JSONEncoder().encode(output) {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .transcribed, payload: data)
        }
        recording.stage = .transcribed
        // Une langue imposee reste la reference ; sinon on retient celle qui a ete
        // detectee, en la reevaluant a chaque passage plutot qu'en la figeant.
        recording.language = resolvedLanguage ?? output.language
        try store.updateProcessingState(
            recordingId: recordingId, stage: .transcribed,
            language: .some(resolvedLanguage ?? output.language))
        return output
    }

    // MARK: - Persistance

    private func persist(
        recordingId: Int64,
        merged: [TranscriptMerger.MergedSegment],
        diarization: [DiarizedSegment],
        language: String?,
        recording: inout Recording
    ) throws {
        // Un locuteur par étiquette renvoyée par le moteur, avec son empreinte moyenne.
        var labels: [String] = []
        for segment in diarization where !labels.contains(segment.speakerLabel) {
            labels.append(segment.speakerLabel)
        }
        labels.sort()

        var speakers: [Speaker] = []
        for (index, label) in labels.enumerated() {
            let turns = diarization.filter { $0.speakerLabel == label }
            let embeddings = turns.map(\.embedding).filter { !$0.isEmpty }
            var speaker = Speaker(
                recordingId: recordingId,
                engineLabel: label,
                displayName: SpeakerNaming.defaultName(forColorIndex: index),
                isNamed: false,
                colorIndex: index,
                speakingTime: turns.reduce(0) { $0 + $1.duration })
            speaker.embeddingVector = embeddings.isEmpty ? nil : VectorCodec.mean(embeddings)
            speakers.append(speaker)
        }

        var pairs: [(segment: Segment, words: [Word])] = []
        var labelForSegment: [Int: String?] = [:]
        for (index, item) in merged.enumerated() {
            let segment = Segment(
                recordingId: recordingId,
                start: item.start,
                end: item.end,
                text: item.text,
                averageConfidence: item.averageConfidence,
                speakerQuality: item.speakerQuality,
                hasOverlap: item.hasOverlap,
                isInaudible: item.isInaudible,
                orderIndex: index)
            let words = item.words.enumerated().map { offset, word in
                Word(
                    segmentId: 0, start: word.start, end: word.end, text: word.text,
                    confidence: word.confidence, orderIndex: offset)
            }
            pairs.append((segment, words))
            labelForSegment[index] = item.speakerLabel
        }

        try store.replaceTranscript(
            recordingId: recordingId, speakers: speakers, segments: pairs,
            labelForSegment: labelForSegment)

        recording.stage = .merged
        if let language { recording.language = language }
        try store.updateProcessingState(
            recordingId: recordingId, stage: .merged,
            language: language.map { Optional($0) })
    }
}

/// Estimation du temps restant à partir du débit observé (UI-04).
struct DurationEstimator: Sendable {
    let mediaDuration: Double
    let startedAt: Date

    func remaining(step: PipelineProgress.Step, fraction: Double) -> Double? {
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed > 2 else { return nil }
        let done = min(max(step.startOffset + step.weight * fraction, 0.001), 0.999)
        let total = elapsed / done
        return max(0, total - elapsed)
    }
}

/// Journal minimal du pipeline : un avertissement ne doit pas passer inaperçu, sans pour
/// autant interrompre un traitement qui a abouti.
struct PipelineLogger: Sendable {
    func warning(_ message: String) {
        FileHandle.standardError.write(Data("[transcriber] \(message)\n".utf8))
    }
}
