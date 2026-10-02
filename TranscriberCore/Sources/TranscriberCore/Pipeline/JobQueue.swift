import Foundation

/// État d'un élément de la file d'attente (UI-03).
public enum JobState: Sendable, Hashable {
    case waiting
    case running(PipelineProgress)
    case done
    case failed(String)
    case cancelled

    public var isFinished: Bool {
        switch self {
        case .done, .failed, .cancelled: return true
        case .waiting, .running: return false
        }
    }
}

/// Nature d'un travail de la file.
public enum JobKind: String, Sendable, Hashable, Codable {
    /// Traitement complet : extraction, diarisation, transcription.
    case transcription
    /// Nouvelle diarisation sur les mots déjà transcrits (DIA-14).
    case rediarization
}

public struct JobItem: Sendable, Hashable, Identifiable {
    public var id: Int64 { recordingId }
    public let recordingId: Int64
    public var title: String
    public var state: JobState
    public var options: ProcessingOptions
    public var enqueuedAt: Date
    public var kind: JobKind = .transcription
    /// Réglages choisis pour cet enregistrement dans la feuille de relance de la diarisation
    /// (voir `TranscriptionPipeline.rediarize`), nil pour suivre ceux qu'il porte.
    public var diarizationChoice: DiarizationOptions?
    /// Anomalies d'un travail terminé avec succès, par exemple un export automatique qui n'a
    /// pas pu écrire. Elles arrivent avec l'état final, dans la même publication : passées
    /// par la progression, elles se perdaient quand le travail finissait juste après.
    public var warnings: [ProcessingWarning] = []
}

/// Travail laissé en plan par une fermeture ou un plantage.
public struct InterruptedJob: Sendable, Hashable, Identifiable {
    public var id: Int64 { recordingId }
    public let recordingId: Int64
    public let title: String
    public let kind: JobKind
    /// Options demandées à la mise en file, nil si elles n'ont pas pu être relues.
    public let options: ProcessingOptions?
    /// Réglages choisis dans la feuille de relance de la diarisation.
    public var diarizationChoice: DiarizationOptions? = nil
    /// Le travail tournait au moment de l'interruption ; les autres attendaient leur tour.
    public let wasRunning: Bool
}

/// File d'attente de traitement : un fichier à la fois, pour ne pas saturer le Neural Engine.
/// Visible, réordonnable et annulable ; un fichier en échec n'interrompt jamais le lot.
///
/// La file est inscrite en base au fil de l'eau : une fermeture ou un plantage au milieu
/// d'un lot laisse de quoi le reprendre entier (`interruptedJobs(in:)`).
public actor JobQueue {

    /// Variable pour suivre un changement de modèle entre deux fichiers
    /// (`replacePipeline(with:)`) : chaque travail capture celui en service à son démarrage.
    private var pipeline: TranscriptionPipeline
    private let store: LibraryStore
    private var items: [JobItem] = []
    private var currentTask: Task<Void, Never>?
    private var runningId: Int64?
    private var continuations: [UUID: AsyncStream<[JobItem]>.Continuation] = [:]
    /// Enregistrements supprimés pendant leur traitement : leur fin ne s'annonce pas.
    private var removedWhileRunning: Set<Int64> = []
    /// Libération des modèles en cours : aucun travail ne démarre avant sa fin, il
    /// reprendrait sinon un modèle en plein démontage.
    private var releasingEngines = false
    /// Dernière progression publiée. L'extraction en émet une par tampon lu, soit plus de
    /// vingt mille en deux secondes pour trois heures d'audio, chacune republiant toute la
    /// liste vers le fil principal : on n'en publie qu'au changement d'étape, à chaque point
    /// gagné, ou au plus deux fois par seconde.
    private var lastPublished: (progress: PipelineProgress, at: Date)?

    public init(pipeline: TranscriptionPipeline, store: LibraryStore) {
        self.pipeline = pipeline
        self.store = store
    }

    // MARK: - Observation

    public var snapshot: [JobItem] { items }

    public func events() -> AsyncStream<[JobItem]> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.yield(items)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func publish() {
        for continuation in continuations.values { continuation.yield(items) }
    }

    // MARK: - Pilotage

    @discardableResult
    public func enqueue(recordingId: Int64, title: String, options: ProcessingOptions = .default)
        -> Bool
    {
        add(
            JobItem(
                recordingId: recordingId, title: title, state: .waiting, options: options,
                enqueuedAt: Date(), kind: .transcription))
    }

    /// Met en file une nouvelle diarisation sur les mots déjà transcrits.
    ///
    /// Elle passait hors de la file : ni progression, ni annulation, rien n'empêchait un
    /// second lancement ou un retraitement simultané du même fichier.
    ///
    /// - Parameters:
    ///   - options: réglages généraux.
    ///   - choice: réglages choisis dans la feuille de relance, nil pour une relance qui suit
    ///     ceux de l'enregistrement (commande de menu). Voir `TranscriptionPipeline.rediarize`.
    @discardableResult
    public func enqueueRediarization(
        recordingId: Int64, title: String, options: ProcessingOptions,
        choice: DiarizationOptions? = nil
    ) -> Bool {
        add(
            JobItem(
                recordingId: recordingId, title: title, state: .waiting, options: options,
                enqueuedAt: Date(), kind: .rediarization, diarizationChoice: choice))
    }

    private func add(_ item: JobItem) -> Bool {
        guard
            !items.contains(where: { $0.recordingId == item.recordingId && !$0.state.isFinished })
        else { return false }
        items.removeAll { $0.recordingId == item.recordingId }
        items.append(item)
        try? store.saveQueuedJob(
            recordingId: item.recordingId, kind: item.kind, options: item.options,
            diarizationChoice: item.diarizationChoice)
        publish()
        startNextIfNeeded()
        return true
    }

    public func cancel(recordingId: Int64) {
        if runningId == recordingId {
            currentTask?.cancel()
        } else if let index = items.firstIndex(where: { $0.recordingId == recordingId }),
            !items[index].state.isFinished
        {
            items[index].state = .cancelled
            try? store.removeQueuedJobs([recordingId])
            publish()
        }
    }

    public func cancelAll() {
        var cancelled: [Int64] = []
        for index in items.indices where !items[index].state.isFinished {
            if items[index].recordingId != runningId {
                items[index].state = .cancelled
                cancelled.append(items[index].recordingId)
            }
        }
        try? store.removeQueuedJobs(cancelled)
        currentTask?.cancel()
        publish()
    }

    /// Retire de la file les travaux d'enregistrements supprimés, en interrompant celui qui
    /// tourne.
    ///
    /// Un fichier supprimé continuait d'occuper le Neural Engine plusieurs minutes, ou
    /// démarrait plus tard, puis la file annonçait l'échec d'un enregistrement qui n'existait
    /// plus. Ses travaux disparaissent sans annonce.
    public func remove(recordingIds: [Int64]) {
        let removed = Set(recordingIds)
        if let runningId, removed.contains(runningId) {
            removedWhileRunning.insert(runningId)
            currentTask?.cancel()
        }
        items.removeAll { removed.contains($0.recordingId) && $0.recordingId != runningId }
        try? store.removeQueuedJobs(Array(removed))
        publish()
    }

    /// Réordonne la file (UI-03). L'élément en cours n'est pas déplaçable.
    ///
    /// - Parameter index: destination exprimée dans les rangs d'avant le retrait, comme la
    ///   donne une liste qu'on réordonne au glisser. Ignorer ce décalage plaçait un rang trop
    ///   bas tout fichier qu'on descendait.
    public func move(recordingId: Int64, to index: Int) {
        guard let current = items.firstIndex(where: { $0.recordingId == recordingId }),
            items[current].state == .waiting
        else { return }
        var destination = min(max(0, index), items.count)
        if destination > current { destination -= 1 }
        let item = items.remove(at: current)
        items.insert(item, at: destination)
        try? store.reorderQueuedJobs(items.filter { !$0.state.isFinished }.map(\.recordingId))
        publish()
    }

    public func clearFinished() {
        items.removeAll { $0.state.isFinished }
        publish()
    }

    /// Libère les modèles quand rien ne tourne ni n'attend, par exemple sur alerte de
    /// pression mémoire ou après quelques minutes d'inactivité : rien ne les libérait avant
    /// la fermeture de l'application. Mesuré après un traitement, le processus garde environ
    /// 70 Mo d'empreinte, modèles compris.
    ///
    /// L'acteur reste réentrant pendant la libération : un travail mis en file entre-temps
    /// attend qu'elle finisse au lieu de démarrer sur des modèles en cours de démontage.
    @discardableResult
    public func releaseEnginesIfIdle() async -> Bool {
        guard !releasingEngines, currentTask == nil,
            !items.contains(where: { $0.state == .waiting })
        else { return false }
        releasingEngines = true
        await pipeline.releaseEngines()
        releasingEngines = false
        startNextIfNeeded()
        return true
    }

    // MARK: - Changement de moteurs entre deux fichiers (lot A3)

    /// Pipelines remplacés pendant qu'un travail tournait avec eux, libérés à sa fin.
    private var retiredPipelines: [TranscriptionPipeline] = []

    /// Confie les travaux qui démarreront ensuite à un autre pipeline, construit avec un
    /// autre modèle ou d'autres unités de calcul. Le travail en cours garde le sien jusqu'au
    /// bout, et l'ancien est libéré dès qu'il ne sert plus.
    ///
    /// Les moteurs n'étaient reconstruits qu'une fois la file vide : dans un lot de dix
    /// fichiers, changer de modèle après le premier laissait les neuf suivants sur l'ancien,
    /// alors que le réglage annonçait le changement pour le fichier suivant.
    public func replacePipeline(with newPipeline: TranscriptionPipeline) {
        retiredPipelines.append(pipeline)
        pipeline = newPipeline
        if currentTask == nil { releaseRetiredPipelines() }
    }

    private func releaseRetiredPipelines() {
        let retired = retiredPipelines
        retiredPipelines = []
        guard !retired.isEmpty else { return }
        Task.detached {
            for pipeline in retired { await pipeline.releaseEngines() }
        }
    }

    // MARK: - Reprise après interruption

    /// Travaux laissés en plan par une fermeture ou un plantage, dans l'ordre de la file.
    ///
    /// Au lancement, seuls les fichiers « en traitement » étaient proposés à la reprise, donc
    /// un seul : ceux qui attendaient leur tour restaient en attente pour toujours, sans
    /// qu'aucune file ne les traite.
    public static func interruptedJobs(in store: LibraryStore) throws -> [InterruptedJob] {
        let rows = try store.queuedJobs()
        let recordings = try store.allRecordings()
        let byId = Dictionary(
            recordings.compactMap { recording in recording.id.map { ($0, recording) } },
            uniquingKeysWith: { first, _ in first })
        var result: [InterruptedJob] = []
        var listed: Set<Int64> = []
        // Un fichier resté « en traitement » sans ligne en file vient d'une version qui ne
        // l'inscrivait pas : il passe en tête, il tournait.
        for recording in recordings.reversed() where recording.status == .processing {
            guard let id = recording.id, !rows.contains(where: { $0.recordingId == id }) else {
                continue
            }
            result.append(
                InterruptedJob(
                    recordingId: id, title: recording.title, kind: .transcription, options: nil,
                    wasRunning: true))
            listed.insert(id)
        }
        for row in rows where !listed.contains(row.recordingId) {
            guard let recording = byId[row.recordingId] else { continue }
            result.append(
                InterruptedJob(
                    recordingId: row.recordingId, title: recording.title, kind: row.kind,
                    options: row.options, diarizationChoice: row.diarizationChoice,
                    wasRunning: recording.status == .processing))
        }
        return result.sorted { $0.wasRunning && !$1.wasRunning }
    }

    /// Renonce à des travaux interrompus : ils quittent la file inscrite en base, et un
    /// fichier resté « en traitement » retrouve l'état que lui vaut ce qu'il contient.
    ///
    /// Un retraitement interrompu laisse la transcription précédente intacte : le fichier
    /// redevient « terminé ». Sans transcription, il redevient « en attente ».
    public static func dismissInterruptedJobs(_ recordingIds: [Int64], in store: LibraryStore)
        throws
    {
        try store.removeQueuedJobs(recordingIds)
        for id in recordingIds {
            guard let recording = try store.recording(id: id), recording.status == .processing
            else { continue }
            let settled: RecordingStatus = try store.hasTranscript(recordingId: id) ? .done : .pending
            try store.updateProcessingState(recordingId: id, status: settled)
        }
    }

    /// Remet en file des travaux interrompus, dans l'ordre reçu.
    ///
    /// - Parameter fallbackOptions: options d'un travail dont celles d'origine n'ont pas pu
    ///   être relues, en général les réglages présents.
    public func restore(_ jobs: [InterruptedJob], fallbackOptions: ProcessingOptions) {
        for job in jobs {
            var options = job.options ?? fallbackOptions
            options.resume = true
            switch job.kind {
            case .transcription:
                enqueue(recordingId: job.recordingId, title: job.title, options: options)
            case .rediarization:
                enqueueRediarization(
                    recordingId: job.recordingId, title: job.title, options: options,
                    choice: job.diarizationChoice)
            }
        }
    }

    // MARK: - Boucle de traitement

    private func startNextIfNeeded() {
        guard currentTask == nil, !releasingEngines,
            let index = items.firstIndex(where: { $0.state == .waiting })
        else { return }

        let item = items[index]
        items[index].state = .running(PipelineProgress(step: .preparing, stepFraction: 0))
        runningId = item.recordingId
        lastPublished = nil
        publish()

        // Une seule tâche relaie la progression, dans l'ordre, en ne gardant que la plus
        // récente quand elle prend du retard. La fin du travail attend que ce relais soit
        // vide : l'état final suit donc toujours la dernière progression, quand une tâche par
        // progression lui laissait la possibilité de la précéder.
        let (stream, continuation) = AsyncStream<PipelineProgress>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let relay = Task {
            for await progress in stream { self.updateProgress(item.recordingId, progress) }
        }
        currentTask = Task { [pipeline] in
            let state: JobState
            var warnings: [ProcessingWarning] = []
            do {
                let report: ProcessingReport
                switch item.kind {
                case .transcription:
                    report = try await pipeline.process(
                        recordingId: item.recordingId, options: item.options,
                        progress: { continuation.yield($0) })
                case .rediarization:
                    report = try await pipeline.rediarize(
                        recordingId: item.recordingId, options: item.options,
                        choice: item.diarizationChoice, progress: { continuation.yield($0) })
                }
                state = .done
                warnings = report.warnings
            } catch {
                state = Self.state(for: error)
            }
            continuation.finish()
            await relay.value
            self.finish(item.recordingId, state: state, warnings: warnings)
        }
    }

    private static func state(for error: any Error) -> JobState {
        if error is CancellationError { return .cancelled }
        if case .cancelled = error as? TranscriberError { return .cancelled }
        return .failed(error.localizedDescription)
    }

    private func updateProgress(_ recordingId: Int64, _ progress: PipelineProgress) {
        guard let index = items.firstIndex(where: { $0.recordingId == recordingId }),
            case .running = items[index].state
        else { return }
        items[index].state = .running(progress)
        let now = Date()
        if let last = lastPublished,
            last.progress.step == progress.step, last.progress.activity == progress.activity,
            progress.warning == nil, progress.overall - last.progress.overall < 0.01,
            now.timeIntervalSince(last.at) < 0.5
        {
            return
        }
        lastPublished = (progress, now)
        publish()
    }

    private func finish(_ recordingId: Int64, state: JobState, warnings: [ProcessingWarning]) {
        let removed = removedWhileRunning.remove(recordingId) != nil
        if removed || !recordingExists(recordingId) {
            items.removeAll { $0.recordingId == recordingId }
        } else if let index = items.firstIndex(where: { $0.recordingId == recordingId }) {
            items[index].state = state
            items[index].warnings = warnings
        }
        try? store.removeQueuedJobs([recordingId])
        runningId = nil
        currentTask = nil
        releaseRetiredPipelines()
        publish()
        // Un échec n'arrête pas le lot : on enchaîne sur le fichier suivant.
        startNextIfNeeded()
    }

    /// L'enregistrement existe-t-il encore ? Une lecture impossible ne dit pas qu'il a
    /// disparu.
    private func recordingExists(_ recordingId: Int64) -> Bool {
        do {
            return try store.recording(id: recordingId) != nil
        } catch {
            return true
        }
    }
}
