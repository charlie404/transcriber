import CryptoKit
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

    /// Travail en cours à l'intérieur d'une étape, quand le nom de l'étape ne suffit pas à
    /// dire ce qui se passe.
    public enum Activity: String, Sendable, Hashable, CaseIterable {
        /// Chargement et compilation des modèles. Mesuré : une trentaine de secondes au
        /// premier traitement après une installation, une mise à jour de l'application ou
        /// de macOS, contre une seconde et demie ensuite, sans aucun avancement mesurable.
        case preparingModels
        /// Regroupement des voix, après la segmentation : la diarisation ne publie plus rien
        /// pendant cette phase, 43 s pour trois heures d'audio, 100 s pour six heures.
        case groupingVoices
        /// Détection de la parole avant la transcription, pour « ignorer les silences ».
        case detectingSpeech
        /// Reprise des passages qui ont dérivé dans une autre langue.
        case checkingLanguage

        /// Libellé à afficher à la place du nom de l'étape.
        public var label: String {
            switch self {
            case .preparingModels:
                return NSLocalizedString(
                    "progress.activity.preparingModels", bundle: .module,
                    value: "Preparing Models", comment: "")
            case .groupingVoices:
                return NSLocalizedString(
                    "progress.activity.groupingVoices", bundle: .module,
                    value: "Grouping Voices", comment: "")
            case .detectingSpeech:
                return NSLocalizedString(
                    "progress.activity.detectingSpeech", bundle: .module,
                    value: "Detecting Speech", comment: "")
            case .checkingLanguage:
                return NSLocalizedString(
                    "progress.activity.checkingLanguage", bundle: .module,
                    value: "Checking Language", comment: "")
            }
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
    ///
    /// Une progression peut être écrasée par la suivante avant d'avoir été lue : c'est
    /// `JobItem.warnings`, rempli à la fin du travail, qui fait foi.
    public let warning: String?
    public let activity: Activity?

    /// Vrai quand l'avancement ne peut pas être mesuré : une barre indéterminée dit alors la
    /// vérité, là où une barre immobile fait croire à un blocage et pousse à annuler.
    public var isIndeterminate: Bool {
        activity == .preparingModels || activity == .groupingVoices
    }

    public init(
        step: Step, stepFraction: Double, estimatedRemaining: Double? = nil,
        warning: String? = nil, activity: Activity? = nil
    ) {
        self.step = step
        self.stepFraction = min(max(stepFraction, 0), 1)
        self.overall = min(1, step.startOffset + step.weight * min(max(stepFraction, 0), 1))
        self.estimatedRemaining = estimatedRemaining
        self.warning = warning
        self.activity = activity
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
    /// Moteurs du traitement. Exposés pour que la transcription en direct partage le même
    /// moteur : chaque session en direct en construisait un autre, qui rechargeait les
    /// modèles à chaque enregistrement et échappait à leur préparation comme à leur
    /// libération.
    public nonisolated let transcriptionEngine: any TranscriptionEngine
    public nonisolated let diarizationEngine: any DiarizationEngine
    private let audioTools: AudioTools

    public init(
        store: LibraryStore,
        workspace: Workspace,
        transcriptionEngine: any TranscriptionEngine,
        diarizationEngine: any DiarizationEngine
    ) {
        self.init(
            store: store, workspace: workspace, transcriptionEngine: transcriptionEngine,
            diarizationEngine: diarizationEngine, audioTools: .system)
    }

    init(
        store: LibraryStore,
        workspace: Workspace,
        transcriptionEngine: any TranscriptionEngine,
        diarizationEngine: any DiarizationEngine,
        audioTools: AudioTools
    ) {
        self.store = store
        self.workspace = workspace
        self.transcriptionEngine = transcriptionEngine
        self.diarizationEngine = diarizationEngine
        self.audioTools = audioTools
    }

    /// Traitements de l'audio que le pipeline délègue. Les tests les remplacent pour faire
    /// échouer une écriture en cours de route ou suivre la détection de parole, deux
    /// situations qu'un fichier d'essai ne produit pas : la seconde demande un modèle.
    struct AudioTools: Sendable {
        var enhance:
            @Sendable (_ audio: URL, _ destination: URL, _ options: AudioEnhancement.Options)
                throws -> URL?
        var compactSpeech:
            @Sendable (
                _ audio: URL, _ destination: URL, _ progress: @escaping @Sendable (Double) -> Void
            ) async throws -> SpeechTimeline?

        static let system = AudioTools(
            enhance: { audio, destination, options in
                try AudioEnhancement.process(
                    audioURL: audio, destination: destination, options: options)
            },
            compactSpeech: { audio, destination, progress in
                try await SpeechCompactor.compact(
                    audioURL: audio, destination: destination, progress: progress)
            })
    }

    // MARK: - Modèles

    /// Charge les modèles des deux moteurs, à lancer en tâche de fond au démarrage.
    ///
    /// La première compilation des modèles par le système prend une trentaine de secondes
    /// après une installation ou une mise à jour : payée au lancement, elle ne l'est plus par
    /// le premier fichier, qui sinon paraissait traité trente fois plus lentement qu'annoncé.
    public func prepareEngines() async throws {
        try await transcriptionEngine.prepare()
        try await diarizationEngine.prepare()
    }

    /// Libère les modèles. À n'appeler que hors traitement : la file s'en assure
    /// (`JobQueue.releaseEnginesIfIdle()`).
    public func releaseEngines() async {
        await transcriptionEngine.release()
        await diarizationEngine.release()
    }

    // MARK: - Traitements

    private enum Mode {
        /// Extraction, diarisation, transcription, fusion : le traitement complet.
        case full
        /// Nouvelle diarisation sur les mots déjà transcrits (DIA-14).
        case diarizationOnly
    }

    /// Traite un enregistrement de bout en bout.
    @discardableResult
    public func process(
        recordingId: Int64,
        options: ProcessingOptions = .default,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> ProcessingReport {
        try await run(recordingId: recordingId, options: options, mode: .full, progress: progress)
    }

    /// DIA-14 · Relance la diarisation seule et réattribue les mots déjà transcrits.
    ///
    /// La transcription en place reste intacte jusqu'à la dernière écriture : une
    /// interruption ne laisse rien à reprendre, et un échec ne la fait pas passer pour un
    /// fichier en erreur.
    ///
    /// - Parameters:
    ///   - options: réglages généraux. Sans `choice`, la diarisation suit ceux de
    ///     l'enregistrement : son seuil et son nombre de locuteurs s'il en a, ces réglages
    ///     sinon, et rien n'est inscrit.
    ///   - choice: réglages choisis pour cet enregistrement dans la feuille de relance. Le
    ///     seuil et le nombre de locuteurs qui diffèrent des réglages généraux deviennent ceux
    ///     de l'enregistrement : la feuille les retrouve en se rouvrant, un retraitement les
    ///     respecte. Ceux qui leur sont égaux n'y sont pas inscrits, et y effacent un choix
    ///     antérieur : inscrire chaque relance figeait le réglage général du moment, et
    ///     déplacer ensuite le curseur des réglages ne changeait plus rien à ce fichier.
    @discardableResult
    public func rediarize(
        recordingId: Int64,
        options: ProcessingOptions,
        choice: DiarizationOptions? = nil,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> ProcessingReport {
        var effective = options
        if let choice {
            let general = options.diarization
            let sameThreshold = abs(choice.clusteringThreshold - general.clusteringThreshold) < 0.000_001
            // 0 dit « automatique » quand les réglages généraux imposent un nombre.
            let speakerCount =
                choice.numberOfSpeakers == general.numberOfSpeakers
                ? nil : (choice.numberOfSpeakers ?? 0)
            try store.updateDiarizationOverrides(
                recordingId: recordingId,
                clusteringThreshold: sameThreshold ? nil : choice.clusteringThreshold,
                forcedSpeakerCount: speakerCount)
            effective.diarization = choice
        }
        return try await run(
            recordingId: recordingId, options: effective, mode: .diarizationOnly, progress: progress)
    }

    private func run(
        recordingId: Int64,
        options: ProcessingOptions,
        mode: Mode,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> ProcessingReport {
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

        // Mots déjà transcrits, que la diarisation seule réattribue sans refaire l'ASR.
        let existingWords = mode == .diarizationOnly ? try transcribedWords(recordingId) : []
        // Sans mots à réattribuer, une relance de la diarisation est un traitement complet.
        let reusesWords = !existingWords.isEmpty
        // La transcription en place ne disparaît qu'à la toute fin : une relance de la seule
        // diarisation ne change donc pas l'état de l'enregistrement pendant qu'elle travaille.
        let marksProgress = !reusesWords

        let startedAt = Date()
        if marksProgress {
            recording.status = .processing
            recording.errorMessage = nil
            recording.asrModel = transcriptionEngine.identifier
            recording.diarizationModel = diarizationEngine.identifier
            // La copie de travail sert aux lectures de tout le traitement, jamais aux
            // écritures : l'utilisateur continue de modifier la même ligne pendant ce temps.
            try store.updateProcessingState(
                recordingId: recordingId, status: .processing,
                asrModel: transcriptionEngine.identifier,
                diarizationModel: diarizationEngine.identifier, errorMessage: .some(nil))
        }

        var report = ProcessingReport()
        do {
            progress(PipelineProgress(step: .preparing, stepFraction: 0))

            // --- 1 et 2 · Démultiplexage et normalisation ------------------------------
            let normalization = try await normalizeStep(
                recording: &recording, options: options, reusesWords: reusesWords,
                report: &report, progress: progress)
            try checkStillWanted(recordingId)

            let estimator = DurationEstimator(
                mediaDuration: recording.duration, startedAt: startedAt)

            // --- 3 · Diarisation -------------------------------------------------------
            let diarized = try await diarizeStep(
                recording: &recording, audioURL: normalization.url, options: options,
                estimator: estimator, progress: progress)
            try checkStillWanted(recordingId)

            // Mots réattribués tels quels, sauf si la piste a changé : ils décriraient alors
            // un autre son, et le texte doit être refait.
            let wordsStillValid = reusesWords && !normalization.trackChanged
            var merged: [TranscriptMerger.MergedSegment]
            var recordedLanguage = recording.language

            if wordsStillValid {
                progress(PipelineProgress(step: .merging, stepFraction: 0.5))
                merged = TranscriptMerger.merge(
                    words: existingWords,
                    diarization: Self.turnsOrSingleSpeaker(diarized.turns, words: existingWords),
                    overlapTurns: diarized.overlapTurns, options: options.merge)
            } else {
                // --- 5 · Transcription -------------------------------------------------
                let transcription = try await transcribeStep(
                    recording: &recording, audioURL: normalization.url, options: options,
                    estimator: estimator, report: &report, progress: progress)
                try checkStillWanted(recordingId)

                // --- 6 · Fusion et post-traitement -------------------------------------
                progress(PipelineProgress(step: .merging, stepFraction: 0.1))
                // Un mémo de quelques secondes peut porter du texte sans que la diarisation
                // y trouve de parole : un locuteur unique vaut mieux qu'un texte sans
                // personne, et bien mieux que l'échec d'autrefois.
                let turns = Self.turnsOrSingleSpeaker(diarized.turns, words: transcription.words)

                // Sans consigne, la langue de référence est celle qui domine le texte, mesurée
                // sur l'ensemble des segments. La détection du moteur ne lit que le début du
                // fichier : un générique en anglais faisait classer anglaise une émission
                // française, retirer les hésitations anglaises et rédiger le résumé en anglais.
                let detected =
                    options.language == nil
                    ? LanguageRepair.dominantLanguage(
                        of: TranscriptMerger.merge(
                            words: transcription.words, diarization: turns, options: options.merge,
                            segmentation: .pauses))
                    : nil
                let referenceLanguage = options.language ?? detected ?? transcription.language

                let processedWords = await TextPostProcessor.apply(
                    options.postProcessing, to: transcription.words, language: referenceLanguage)
                // La reprise juge une dérive segment par segment : elle travaille sur des
                // segments coupés à chaque pause, comme elle a été calibrée. Les mots sont
                // regroupés en phrases ensuite, pour la lecture.
                merged = TranscriptMerger.merge(
                    words: processedWords, diarization: turns,
                    overlapTurns: diarized.overlapTurns, options: options.merge,
                    segmentation: .pauses)
                progress(PipelineProgress(step: .merging, stepFraction: 0.5))

                // Réparation des passages ayant dérivé dans une autre langue : ils sont
                // re-transcrits seuls, hors du contexte qui a produit l'erreur.
                let beforeRepair = merged
                let repair = try await LanguageRepair.repair(
                    segments: merged,
                    audioURL: normalization.url,
                    engine: transcriptionEngine,
                    expectedLanguage: options.language ?? detected,
                    options: options.languageRepair,
                    progress: { value in
                        progress(
                            PipelineProgress(
                                step: .merging, stepFraction: 0.5 + value * 0.4,
                                activity: .checkingLanguage))
                    })
                merged = repair.segments
                // Les passages repris sortent bruts du moteur : sans ce second passage ils
                // échapperaient au lexique et au retrait des hésitations appliqués plus haut,
                // au milieu d'un document qui, lui, en a été nettoyé. La langue est celle dans
                // laquelle la reprise a re-transcrit. Seuls les segments réellement remplacés
                // sont repris : les règles de remplacement ne sont pas idempotentes, les
                // rejouer sur les autres les appliquerait deux fois.
                if !options.postProcessing.isIdentity, let language = repair.outcome.dominantLanguage,
                    repair.outcome.didChangeAnything, beforeRepair.count == merged.count
                {
                    for index in merged.indices where merged[index] != beforeRepair[index] {
                        let processed = await TextPostProcessor.apply(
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
                    // Le nombre de passages gardés compte autant que celui des passages
                    // repris : une reprise qui n'aboutit jamais doit se voir.
                    logger.warning(
                        "langue reprise sur \(repair.outcome.repaired) passage(s) de \(repair.outcome.suspected) suspect(s), \(repair.outcome.kept) garde(s)")
                }
                merged = TranscriptMerger.merge(
                    words: merged.filter { !$0.isInaudible }.flatMap(\.words)
                        .sorted { $0.start < $1.start },
                    diarization: turns, overlapTurns: diarized.overlapTurns,
                    options: options.merge, segmentation: .sentences)
                recordedLanguage = referenceLanguage
            }
            progress(PipelineProgress(step: .merging, stepFraction: 0.9))
            try checkStillWanted(recordingId)

            // Les noms et rattachements de la transcription remplacée passent aux nouveaux
            // locuteurs qui leur correspondent, sauf si la piste a changé : l'ancien texte
            // parlait alors d'un autre son.
            let carried =
                normalization.trackChanged
                ? [:] : try carriedIdentities(recordingId: recordingId, newTurns: diarized.turns)

            try persist(
                recordingId: recordingId, merged: merged, turns: Self.speakerTurns(merged, diarized.turns),
                language: recordedLanguage, carried: carried, recording: &recording)
            progress(PipelineProgress(step: .merging, stepFraction: 1))

            // --- Bibliothèque de voix ---------------------------------------------------
            progress(PipelineProgress(step: .finishing, stepFraction: 0.3))
            if options.identifySpeakers {
                try? identifyUnnamedSpeakers(
                    recordingId: recordingId, threshold: options.voiceSimilarityThreshold)
            }

            report.foundNoSpeech = merged.isEmpty
            let finalStatus: RecordingStatus = merged.isEmpty ? .noSpeech : .done
            recording.status = finalStatus
            recording.stage = .completed
            recording.errorMessage = nil
            try store.updateProcessingState(
                recordingId: recordingId, status: finalStatus, stage: .completed,
                diarizationModel: .some(diarizationEngine.identifier), errorMessage: .some(nil))
            // L'audio normalisé reste, et le point de reprise qui dit comment il a été produit
            // avec lui : sans ce dernier, changer de piste, de canaux ou de traitement du son
            // puis retraiter reprenait l'ancien audio sans rien dire.
            try? store.clearCheckpoint(recordingId: recordingId, stage: .diarized)
            try? store.clearCheckpoint(recordingId: recordingId, stage: .transcribed)

            // Export automatique vers le dossier de notes, avant les scripts pour qu'un
            // script puisse travailler sur le fichier produit. Un échec d'écriture est
            // rapporté à l'appelant, jamais écrit dans `errorMessage` : cette colonne dit que
            // la transcription a échoué, et la remplir ici ferait passer un fichier transcrit
            // avec succès pour un fichier en erreur dans toute la bibliothèque.
            if options.noteExport.isEnabled {
                do {
                    _ = try reexportNote(recordingId: recordingId, settings: options.noteExport)
                } catch {
                    logger.warning("export de note : \(error.localizedDescription)")
                    report.warnings.append(
                        ProcessingWarning(kind: .noteExport, message: error.localizedDescription))
                    progress(
                        PipelineProgress(
                            step: .finishing, stepFraction: 0.9,
                            warning: error.localizedDescription))
                }
            }

            // AUT-05 : les scripts de l'utilisateur s'exécutent en dernier, et leur échec
            // ne remet jamais en cause la transcription qui vient d'aboutir. Une relance de
            // la seule diarisation n'est pas un traitement : elle ne les redéclenche pas.
            if mode == .full, !options.postProcessingScripts.isEmpty,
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
            return report
        } catch let error where Self.isCancellation(error) {
            if marksProgress {
                recording.status = .cancelled
                try? store.updateProcessingState(recordingId: recordingId, status: .cancelled)
            }
            throw TranscriberError.cancelled
        } catch {
            if marksProgress {
                recording.status = .failed
                recording.errorMessage = error.localizedDescription
                try? store.updateProcessingState(
                    recordingId: recordingId, status: .failed,
                    errorMessage: .some(error.localizedDescription))
            }
            throw error
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if case .cancelled = error as? TranscriberError { return true }
        return false
    }

    /// Un enregistrement supprimé pendant son traitement n'a plus rien à attendre de lui :
    /// continuer occupait le Neural Engine plusieurs minutes, puis annonçait l'échec d'un
    /// fichier qui n'existait plus.
    private func checkStillWanted(_ recordingId: Int64) throws {
        try Task.checkCancellation()
        let row: Recording?
        do {
            row = try store.recording(id: recordingId)
        } catch {
            // Une lecture impossible ne dit pas que la ligne a disparu : on continue.
            return
        }
        if row == nil { throw CancellationError() }
    }

    // MARK: - Export de la note

    /// Réécrit la note de l'export automatique d'après l'état présent de l'enregistrement.
    ///
    /// La note n'était écrite qu'en fin de traitement : renommer l'enregistrement, nommer
    /// ses locuteurs ou corriger le texte ne changeait ni le fichier ni son nom, contre ce
    /// que promettaient l'aide et le README. L'application appelle cette fonction après
    /// chacun de ces gestes ; le même fichier est réécrit, et renommé avec l'enregistrement.
    ///
    /// - Returns: le fichier écrit, nil si l'export automatique est éteint ou si
    ///   l'enregistrement n'existe plus.
    @discardableResult
    public nonisolated func reexportNote(recordingId: Int64, settings: NoteExporter.Settings)
        throws -> URL?
    {
        guard settings.isEnabled, let document = try store.loadDocument(recordingId: recordingId)
        else { return nil }
        // Un fichier sans transcription n'a rien à écrire : ni en traitement, ni muet.
        guard !document.segments.isEmpty else { return nil }
        let written = try NoteExporter().write(
            document, settings: settings, previousPath: document.recording.exportedNotePath)
        try store.updateExportedNotePath(recordingId: recordingId, path: written.path)
        return written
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
        /// Traitement du son demandé.
        var enhancement: AudioEnhancement.Options
        /// Absent des points de reprise écrits avant qu'il n'y figure : la première piste.
        var audioTrackIndex: Int?
        /// Le traitement du son demandé a échoué : la reprise suivante le retente.
        var enhancementFailed: Bool?
    }

    private struct DiarizationCheckpoint: Codable {
        /// Options résolues, celles réellement passées au moteur.
        var options: DiarizationOptions
        /// Le mode de canaux commande la diarisation par voie, et reste modifiable après coup.
        var channelMode: ChannelMode
        /// Tours exclusifs, ceux qui attribuent les mots.
        var segments: [DiarizedSegment]
        /// Tours d'origine, superposés là où deux voix parlent ensemble.
        var overlapTurns: [DiarizedSegment]?
    }

    private struct TranscriptionCheckpoint: Codable {
        /// Moteur qui a produit le texte : changer de modèle doit refaire la transcription.
        var engine: String
        /// Consigne de langue de ce passage, nil en détection automatique.
        var language: String?
        var removeSilences: Bool
        var output: TranscriptionOutput
    }

    // MARK: - Étapes

    private struct NormalizationOutcome {
        let url: URL
        /// La piste retenue n'est plus celle de l'audio précédent : le texte déjà transcrit
        /// appartient à un autre son.
        let trackChanged: Bool
    }

    /// - Parameter reusesWords: relance de la diarisation qui réattribuera les mots en place.
    private func normalizeStep(
        recording: inout Recording,
        options: ProcessingOptions,
        reusesWords: Bool,
        report: inout ProcessingReport,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> NormalizationOutcome {
        guard let recordingId = recording.id else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "pipeline.recordingIdentifier", bundle: .module, value: "recording identifier",
                    comment: ""))
        }
        let directory = workspace.directory(forRecording: recordingId)
        let destination = directory.appendingPathComponent("audio-16k.wav")
        let enhancedDestination = directory.appendingPathComponent("audio-16k-traite.wav")

        // Les réglages ont pu changer depuis le lancement, notamment la piste et les canaux
        // choisis dans « Piste et canaux » juste avant de relancer.
        let current = (try? store.recording(id: recordingId)) ?? recording
        recording.channelMode = current.channelMode
        recording.audioTrackIndex = current.audioTrackIndex

        let previous = (try? store.checkpoint(recordingId: recordingId, stage: .normalized))
            .flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(NormalizationCheckpoint.self, from: $0) }
        let existing = current.normalizedAudioPath.flatMap {
            FileManager.default.fileExists(atPath: $0) ? $0 : nil
        }

        var trackChanged: Bool
        let inputsChanged: Bool
        /// Empreinte de l'audio d'une version antérieure dont la piste est inconnue : la
        /// comparer à celle de l'audio réextrait dit si la piste a changé.
        var previousDigest: SHA256.Digest?
        if let previous {
            trackChanged = (previous.audioTrackIndex ?? 0) != recording.audioTrackIndex
            inputsChanged =
                trackChanged || previous.channelMode != recording.channelMode
                || previous.enhancement != options.enhancement
                || previous.enhancementFailed == true
        } else if let existing {
            // Audio produit avant que ses réglages ne soient mémorisés : on ne refait
            // l'extraction, qui peut durer des minutes, que sur un indice qu'il ne correspond
            // plus aux réglages.
            switch await legacyAudio(existing, recording: recording, options: options) {
            case .matches:
                trackChanged = false
                inputsChanged = false
            case .mismatch(let changedTrack):
                trackChanged = changedTrack
                inputsChanged = true
            case .unknownTrack where reusesWords:
                // Une relance de la diarisation travaille sur l'audio qui a produit les mots :
                // c'est celui-ci. Le réextraire de la piste choisie aujourd'hui, peut-être une
                // autre, aurait fait refaire le texte et perdre les noms sans raison connue.
                progress(PipelineProgress(step: .extracting, stepFraction: 1))
                return NormalizationOutcome(url: URL(fileURLWithPath: existing), trackChanged: false)
            case .unknownTrack:
                // Revenir à la première piste après avoir traité la seconde reprenait l'audio de
                // la seconde : faute de savoir, on réextrait, et l'empreinte tranchera.
                previousDigest = Self.digest(of: destination)
                trackChanged = true
                inputsChanged = true
            }
        } else {
            trackChanged = false
            inputsChanged = true
        }

        if options.resume, !inputsChanged, let existing {
            progress(PipelineProgress(step: .extracting, stepFraction: 1))
            return NormalizationOutcome(url: URL(fileURLWithPath: existing), trackChanged: false)
        }
        // La diarisation et la transcription en cache décrivent un audio qui n'existe plus.
        try? store.clearCheckpoint(recordingId: recordingId, stage: .diarized)
        try? store.clearCheckpoint(recordingId: recordingId, stage: .transcribed)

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
        if let previousDigest {
            // Même audio, octet pour octet : la piste n'a pas changé, les noms restent.
            trackChanged = Self.digest(of: normalized.url) != previousDigest
        }
        var produced = normalized.url
        var enhancementFailed = false
        let enhancedPeaks = enhancedDestination.deletingPathExtension().appendingPathExtension("peaks")

        // PRE-03 et PRE-04 : le traitement s'applique sur l'audio normalisé, jamais sur la
        // source, qui reste intacte.
        if !options.enhancement.isIdentity, normalized.url.pathExtension == "wav" {
            do {
                if let result = try audioTools.enhance(
                    normalized.url, enhancedDestination, options.enhancement)
                {
                    produced = result
                    // Le chemin des crêtes se déduit du nom de l'audio : un dérivé promu audio
                    // de référence doit écrire les siennes, sinon la timeline cherche un
                    // fichier qui n'existe pas. Elles sont refaites à chaque passage, celles
                    // d'un traitement précédent décrivant un autre son.
                    let peaks = result.deletingPathExtension().appendingPathExtension("peaks")
                    if let values = try? AudioNormalizer.computeWaveform(
                        fileURL: result, buckets: AudioNormalizer.waveformBuckets),
                        !values.isEmpty
                    {
                        try? VectorCodec.encode(values).write(to: peaks)
                    }
                }
            } catch {
                // Un fichier interrompu en cours d'écriture restait jusqu'au passage suivant,
                // 115 Mo par heure et par voie, sans plus servir à rien.
                try? FileManager.default.removeItem(at: enhancedDestination)
                try? FileManager.default.removeItem(at: enhancedPeaks)
                // Le fichier est transcrit sur l'audio d'origine : c'est un avertissement, pas
                // un échec, mais il doit se voir, sans quoi l'option paraît inefficace.
                enhancementFailed = true
                logger.warning("traitement du son : \(error.localizedDescription)")
                report.warnings.append(
                    ProcessingWarning(
                        kind: .audioEnhancement,
                        message: String(
                            format: NSLocalizedString(
                                "pipeline.enhancementFailed", bundle: .module,
                                value:
                                    "Loudness leveling and noise reduction could not be applied (%@). The original audio was used.",
                                comment: ""), error.localizedDescription)))
            }
        } else {
            // Un dérivé traité laissé par un passage précédent ne correspond plus à rien, et
            // pèse autant que l'audio normalisé : 115 Mo par heure et par voie.
            try? FileManager.default.removeItem(at: enhancedDestination)
            try? FileManager.default.removeItem(at: enhancedPeaks)
        }

        if let data = try? JSONEncoder().encode(
            NormalizationCheckpoint(
                channelMode: recording.channelMode, enhancement: options.enhancement,
                audioTrackIndex: recording.audioTrackIndex, enhancementFailed: enhancementFailed))
        {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .normalized, payload: data)
        }
        recording.normalizedAudioPath = produced.path
        recording.stage = .normalized
        try store.updateProcessingState(
            recordingId: recordingId, stage: .normalized, duration: normalized.duration,
            normalizedAudioPath: .some(produced.path))
        return NormalizationOutcome(url: produced, trackChanged: trackChanged)
    }

    /// Ce que l'on sait de l'audio d'un passage antérieur, dont les réglages n'ont pas été
    /// mémorisés.
    private enum LegacyAudio {
        /// Il correspond aux réglages d'aujourd'hui.
        case matches
        /// Il ne leur correspond manifestement plus ; `trackChanged` dit si la piste en est la
        /// cause.
        case mismatch(trackChanged: Bool)
        /// La source porte plusieurs pistes et rien ne dit laquelle l'a produit : la piste
        /// retenue alors était celle choisie au moment du traitement, pas forcément
        /// l'actuelle.
        case unknownTrack
    }

    private func legacyAudio(_ path: String, recording: Recording, options: ProcessingOptions)
        async -> LegacyAudio
    {
        // Une source illisible ne se réextrairait pas : on la tient pour une piste unique.
        let source = try? await MediaInspector.inspect(recording.sourceURL)
        if (source?.audioTracks.count ?? 1) > 1 { return .unknownTrack }
        // Une seule piste : c'est elle qui a servi.
        if recording.audioTrackIndex != 0 { return .mismatch(trackChanged: true) }
        // Le dérivé traité porte un nom à lui : sa présence doit suivre le réglage.
        let isEnhanced = path.hasSuffix("audio-16k-traite.wav")
        if isEnhanced == options.enhancement.isIdentity { return .mismatch(trackChanged: false) }
        let channels = AudioNormalizer.channelCount(of: URL(fileURLWithPath: path))
        switch recording.channelMode {
        case .mixed:
            return channels > 1 ? .mismatch(trackChanged: false) : .matches
        case .separatedSources:
            // Un audio mono ne trahit un mélange que si la source avait plusieurs voies.
            guard channels == 1, (source?.audioTracks.first?.channelCount ?? 1) > 1 else {
                return .matches
            }
            return .mismatch(trackChanged: false)
        }
    }

    /// Empreinte d'un fichier, lue par blocs plutôt que chargée : 115 Mo par heure d'audio.
    private static func digest(of url: URL) -> SHA256.Digest? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize()
    }

    private struct DiarizationOutcome {
        /// Tours exclusifs, un seul locuteur à la fois : ceux qui attribuent les mots.
        let turns: [DiarizedSegment]
        /// Tours d'origine, superposés là où deux voix parlent ensemble.
        let overlapTurns: [DiarizedSegment]
    }

    private func diarizeStep(
        recording: inout Recording,
        audioURL: URL,
        options: ProcessingOptions,
        estimator: DurationEstimator,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> DiarizationOutcome {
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
        if let forced = current.forcedSpeakerCount {
            // 0 : « automatique » choisi pour ce fichier contre un nombre imposé en général.
            diarizationOptions.numberOfSpeakers = forced > 0 ? forced : nil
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
            return DiarizationOutcome(
                turns: cached.segments, overlapTurns: cached.overlapTurns ?? cached.segments)
        }

        if await !diarizationEngine.isPrepared {
            progress(PipelineProgress(step: .diarizing, stepFraction: 0, activity: .preparingModels))
            try await diarizationEngine.prepare()
        }

        let channelCount = AudioNormalizer.channelCount(of: audioURL)
        let outcome: DiarizationOutcome

        if channelMode == .separatedSources, channelCount > 1 {
            // DIA-13 · Chaque canal porte une source distincte : on les diarise séparément
            // pour que la diaphonie entre voies ne fusionne pas deux personnes.
            outcome = try await diarizeByChannel(
                audioURL: audioURL, channelCount: channelCount, options: diarizationOptions,
                directory: audioURL.deletingLastPathComponent(), estimator: estimator,
                progress: progress)
        } else {
            let raw = try await diarizationEngine.diarize(
                audioURL: audioURL, options: diarizationOptions,
                report: { value in
                    progress(
                        PipelineProgress(
                            step: .diarizing, stepFraction: value.fraction,
                            estimatedRemaining: estimator.remaining(
                                step: .diarizing, fraction: value.fraction),
                            activity: value.activity))
                })
            outcome = DiarizationOutcome(
                turns: TranscriptMerger.exclusiveTurns(
                    raw, minimumDuration: diarizationOptions.minimumTurnDuration),
                overlapTurns: raw)
        }

        if let data = try? JSONEncoder().encode(
            DiarizationCheckpoint(
                options: diarizationOptions, channelMode: channelMode, segments: outcome.turns,
                overlapTurns: outcome.overlapTurns))
        {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .diarized, payload: data)
        }
        recording.stage = .diarized
        try store.updateProcessingState(recordingId: recordingId, stage: .diarized)
        return outcome
    }

    /// Diarise chaque canal séparément, puis réunit les tours de parole sur une même
    /// timeline en distinguant les voies.
    ///
    /// Chaque voie est aplatie pour elle seule, comme elle l'était dans le diariseur : deux
    /// voies qui parlent en même temps restent superposées, c'est précisément ce que la
    /// détection des voix superposées doit voir.
    private func diarizeByChannel(
        audioURL: URL,
        channelCount: Int,
        options: DiarizationOptions,
        directory: URL,
        estimator: DurationEstimator,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> DiarizationOutcome {
        var turns: [DiarizedSegment] = []
        var overlapTurns: [DiarizedSegment] = []
        for channel in 0..<channelCount {
            try Task.checkCancellation()
            let channelURL = directory.appendingPathComponent("channel-\(channel).wav")
            _ = try AudioNormalizer.extractChannel(channel, from: audioURL, to: channelURL)
            defer { try? FileManager.default.removeItem(at: channelURL) }
            let prefix = ChannelNaming.label(forChannel: channel, of: channelCount)
            let base = Double(channel) / Double(channelCount)
            let span = 1.0 / Double(channelCount)

            let raw = try await diarizationEngine.diarize(
                audioURL: channelURL, options: options,
                report: { value in
                    let fraction = base + span * value.fraction
                    progress(
                        PipelineProgress(
                            step: .diarizing, stepFraction: fraction,
                            estimatedRemaining: estimator.remaining(
                                step: .diarizing, fraction: fraction),
                            activity: value.activity))
                })
            func labelled(_ segments: [DiarizedSegment]) -> [DiarizedSegment] {
                segments.map {
                    DiarizedSegment(
                        speakerLabel: "\(prefix) · \($0.speakerLabel)",
                        start: $0.start, end: $0.end, quality: $0.quality,
                        embedding: $0.embedding)
                }
            }
            turns.append(
                contentsOf: labelled(
                    TranscriptMerger.exclusiveTurns(raw, minimumDuration: options.minimumTurnDuration)))
            overlapTurns.append(contentsOf: labelled(raw))
        }
        return DiarizationOutcome(
            turns: turns.sorted { $0.start < $1.start },
            overlapTurns: overlapTurns.sorted { $0.start < $1.start })
    }

    /// Part de l'étape de transcription occupée par la détection de parole, quand l'option
    /// « ignorer les silences » est cochée. Mesuré sur une heure d'audio : 3,3 s de détection,
    /// chargement du détecteur compris, puis 20 s de transcription. La barre restait figée
    /// pendant la détection, son avancement étant jeté.
    static let speechDetectionShare = 0.15

    private func transcribeStep(
        recording: inout Recording,
        audioURL: URL,
        options: ProcessingOptions,
        estimator: DurationEstimator,
        report: inout ProcessingReport,
        progress: @Sendable @escaping (PipelineProgress) -> Void
    ) async throws -> TranscriptionOutput {
        guard let recordingId = recording.id else {
            throw TranscriberError.notFound(
                NSLocalizedString(
                    "pipeline.recordingIdentifier", bundle: .module, value: "recording identifier",
                    comment: ""))
        }

        // La consigne est celle de l'utilisateur, jamais la langue retenue par un passage
        // antérieur : `recording.language` est un résultat. La transmettre en détection
        // automatique figeait au second passage la langue du premier, avec l'effet d'une
        // langue imposée, et une étiquette fausse ne se corrigeait jamais.
        let language = options.language

        if options.resume,
            let data = try? store.checkpoint(recordingId: recordingId, stage: .transcribed),
            let cached = try? JSONDecoder().decode(TranscriptionCheckpoint.self, from: data),
            cached.engine == transcriptionEngine.identifier, cached.language == language,
            cached.removeSilences == options.removeSilences
        {
            progress(PipelineProgress(step: .transcribing, stepFraction: 1))
            return cached.output
        }

        if await !transcriptionEngine.isPrepared {
            progress(
                PipelineProgress(step: .transcribing, stepFraction: 0, activity: .preparingModels))
            try await transcriptionEngine.prepare()
        }

        // PRE-02 · Retrait des silences : on transcrit un audio compacté puis on replace
        // les horodatages sur la timeline d'origine.
        var transcriptionURL = audioURL
        var timeline: SpeechTimeline?
        let compacted = audioURL.deletingLastPathComponent()
            .appendingPathComponent("audio-speech.wav")
        // Le fichier compacté ne sert qu'à cette étape : gardé, il occupait 90 Mo par heure
        // d'audio jusqu'à la suppression de l'enregistrement.
        defer { try? FileManager.default.removeItem(at: compacted) }
        // La détection de parole prend le début de l'étape, la transcription le reste : la
        // barre avance pendant l'une puis l'autre sans jamais reculer.
        let detectionShare = options.removeSilences ? Self.speechDetectionShare : 0
        if options.removeSilences {
            do {
                if let result = try await audioTools.compactSpeech(
                    audioURL, compacted,
                    { value in
                        let fraction = value * detectionShare
                        progress(
                            PipelineProgress(
                                step: .transcribing, stepFraction: fraction,
                                estimatedRemaining: estimator.remaining(
                                    step: .transcribing, fraction: fraction),
                                activity: .detectingSpeech))
                    })
                {
                    transcriptionURL = compacted
                    timeline = result
                }
            } catch let error where Self.isCancellation(error) {
                throw error
            } catch {
                // Le fichier est transcrit en entier, ce qui ne change rien au texte. Mais
                // l'option, cochée, paraissait inefficace : il faut dire pourquoi.
                logger.warning("retrait des silences : \(error.localizedDescription)")
                report.warnings.append(
                    ProcessingWarning(
                        kind: .silenceSkipping,
                        message: String(
                            format: NSLocalizedString(
                                "pipeline.silenceSkippingFailed", bundle: .module,
                                value:
                                    "Silences could not be skipped (%@). The whole file was transcribed.",
                                comment: ""), error.localizedDescription)))
            }
        }

        var output = try await transcriptionEngine.transcribe(
            audioURL: transcriptionURL,
            language: language,
            progress: { value in
                let fraction = detectionShare + value * (1 - detectionShare)
                progress(
                    PipelineProgress(
                        step: .transcribing, stepFraction: fraction,
                        estimatedRemaining: estimator.remaining(
                            step: .transcribing, fraction: fraction)))
            })

        if let timeline {
            output = TranscriptionOutput(
                text: output.text, words: timeline.remap(output.words),
                language: output.language, confidence: output.confidence)
        }

        if let data = try? JSONEncoder().encode(
            TranscriptionCheckpoint(
                engine: transcriptionEngine.identifier, language: language,
                removeSilences: options.removeSilences, output: output))
        {
            try? store.saveCheckpoint(recordingId: recordingId, stage: .transcribed, payload: data)
        }
        recording.stage = .transcribed
        try store.updateProcessingState(
            recordingId: recordingId, stage: .transcribed,
            asrModel: .some(transcriptionEngine.identifier))
        return output
    }

    // MARK: - Fusion

    /// Tour unique couvrant tout le texte, quand la diarisation n'a trouvé personne.
    static func turnsOrSingleSpeaker(_ turns: [DiarizedSegment], words: [TranscribedWord])
        -> [DiarizedSegment]
    {
        guard turns.isEmpty, let first = words.first else { return turns }
        let start = words.map(\.start).min() ?? first.start
        let end = words.map(\.end).max() ?? first.end
        return [DiarizedSegment(speakerLabel: "S1", start: start, end: max(end, start))]
    }

    /// Tours qui fondent les locuteurs persistés : ceux de la diarisation, ou le tour unique
    /// qui la remplace quand elle n'a rien trouvé alors que des segments existent.
    static func speakerTurns(
        _ merged: [TranscriptMerger.MergedSegment], _ turns: [DiarizedSegment]
    ) -> [DiarizedSegment] {
        guard turns.isEmpty, !merged.isEmpty else { return turns }
        let labelled = merged.compactMap(\.speakerLabel)
        guard let label = labelled.first else { return turns }
        return [
            DiarizedSegment(
                speakerLabel: label, start: merged.first?.start ?? 0, end: merged.last?.end ?? 0)
        ]
    }

    /// Mots de la transcription en place, dans l'ordre du temps.
    private func transcribedWords(_ recordingId: Int64) throws -> [TranscribedWord] {
        guard let document = try store.loadDocument(recordingId: recordingId) else { return [] }
        return document.segments
            .compactMap(\.id)
            .flatMap { document.words[$0] ?? [] }
            .sorted { $0.start < $1.start }
            .map {
                TranscribedWord(
                    text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence)
            }
    }

    // MARK: - Persistance

    private func carriedIdentities(recordingId: Int64, newTurns: [DiarizedSegment]) throws
        -> [String: SpeakerCarryOver.Identity]
    {
        let layout = try store.transcriptLayout(recordingId: recordingId)
        return SpeakerCarryOver.identities(
            previousSpeakers: layout.speakers, previousSegments: layout.segments,
            newTurns: newTurns)
    }

    private func persist(
        recordingId: Int64,
        merged: [TranscriptMerger.MergedSegment],
        turns: [DiarizedSegment],
        language: String?,
        carried: [String: SpeakerCarryOver.Identity],
        recording: inout Recording
    ) throws {
        // Un locuteur par étiquette renvoyée par le moteur, avec son empreinte moyenne.
        var labels: [String] = []
        for segment in turns where !labels.contains(segment.speakerLabel) {
            labels.append(segment.speakerLabel)
        }
        labels.sort()

        var speakers: [Speaker] = []
        for (index, label) in labels.enumerated() {
            let labelTurns = turns.filter { $0.speakerLabel == label }
            let embeddings = labelTurns.map(\.embedding).filter { !$0.isEmpty }
            var speaker = Speaker(
                recordingId: recordingId,
                engineLabel: label,
                displayName: SpeakerNaming.defaultName(forColorIndex: index),
                isNamed: false,
                colorIndex: index,
                speakingTime: labelTurns.reduce(0) { $0 + $1.duration })
            speaker.embeddingVector = embeddings.isEmpty ? nil : VectorCodec.mean(embeddings)
            if let identity = carried[label] {
                if let name = identity.displayName {
                    speaker.displayName = name
                    speaker.isNamed = true
                }
                speaker.personId = identity.personId
            }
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

    /// VOX-02 · Nomme les locuteurs reconnus dans la bibliothèque de voix, en épargnant ceux
    /// qu'un nom ou un rattachement reporté désigne déjà : une identification automatique ne
    /// doit pas écraser ce que l'utilisateur a choisi, ni attribuer à quelqu'un d'autre une
    /// personne qu'un locuteur porte déjà.
    private func identifyUnnamedSpeakers(recordingId: Int64, threshold: Float) throws {
        let library = VoiceLibrary(store: store, similarityThreshold: threshold)
        let speakers = try store.database.read { db in
            try Speaker.filter(Column("recordingId") == recordingId).fetchAll(db)
        }
        var claimed = Set(speakers.compactMap(\.personId))
        for speaker in speakers.sorted(by: { $0.speakingTime > $1.speakingTime })
        where !speaker.isNamed && speaker.personId == nil {
            guard let speakerId = speaker.id, let vector = speaker.embeddingVector,
                let match = try library.bestMatch(for: vector), !claimed.contains(match.personId)
            else { continue }
            claimed.insert(match.personId)
            try store.database.write { db in
                guard var value = try Speaker.fetchOne(db, key: speakerId) else { return }
                value.personId = match.personId
                value.displayName = match.personName
                value.isNamed = true
                try value.update(db)
            }
        }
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
