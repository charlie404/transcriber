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

public struct JobItem: Sendable, Hashable, Identifiable {
    public var id: Int64 { recordingId }
    public let recordingId: Int64
    public var title: String
    public var state: JobState
    public var options: ProcessingOptions
    public var enqueuedAt: Date
}

/// File d'attente de traitement : un fichier à la fois, pour ne pas saturer le Neural Engine.
/// Visible, réordonnable et annulable ; un fichier en échec n'interrompt jamais le lot.
public actor JobQueue {

    private let pipeline: TranscriptionPipeline
    private let store: LibraryStore
    private var items: [JobItem] = []
    private var currentTask: Task<Void, Never>?
    private var runningId: Int64?
    private var continuations: [UUID: AsyncStream<[JobItem]>.Continuation] = [:]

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
        guard !items.contains(where: { $0.recordingId == recordingId && !$0.state.isFinished })
        else { return false }
        items.removeAll { $0.recordingId == recordingId }
        items.append(
            JobItem(
                recordingId: recordingId, title: title, state: .waiting, options: options,
                enqueuedAt: Date()))
        publish()
        startNextIfNeeded()
        return true
    }

    public func cancel(recordingId: Int64) {
        if runningId == recordingId {
            currentTask?.cancel()
        } else if let index = items.firstIndex(where: { $0.recordingId == recordingId }) {
            items[index].state = .cancelled
            publish()
        }
    }

    public func cancelAll() {
        for index in items.indices where !items[index].state.isFinished {
            if items[index].recordingId != runningId { items[index].state = .cancelled }
        }
        currentTask?.cancel()
        publish()
    }

    /// Réordonne la file (UI-03). L'élément en cours n'est pas déplaçable.
    public func move(recordingId: Int64, to index: Int) {
        guard let current = items.firstIndex(where: { $0.recordingId == recordingId }),
            items[current].state == .waiting
        else { return }
        let item = items.remove(at: current)
        items.insert(item, at: min(max(0, index), items.count))
        publish()
    }

    public func clearFinished() {
        items.removeAll { $0.state.isFinished }
        publish()
    }

    // MARK: - Boucle de traitement

    private func startNextIfNeeded() {
        guard currentTask == nil,
            let index = items.firstIndex(where: { $0.state == .waiting })
        else { return }

        let item = items[index]
        items[index].state = .running(PipelineProgress(step: .preparing, stepFraction: 0))
        runningId = item.recordingId
        publish()

        currentTask = Task { [pipeline] in
            do {
                try await pipeline.process(
                    recordingId: item.recordingId, options: item.options,
                    progress: { progress in
                        Task { await self.updateProgress(item.recordingId, progress) }
                    })
                await self.finish(item.recordingId, state: .done)
            } catch is CancellationError {
                await self.finish(item.recordingId, state: .cancelled)
            } catch let error as TranscriberError {
                if case .cancelled = error {
                    await self.finish(item.recordingId, state: .cancelled)
                } else {
                    await self.finish(item.recordingId, state: .failed(error.localizedDescription))
                }
            } catch {
                await self.finish(item.recordingId, state: .failed(error.localizedDescription))
            }
        }
    }

    private func updateProgress(_ recordingId: Int64, _ progress: PipelineProgress) {
        guard let index = items.firstIndex(where: { $0.recordingId == recordingId }),
            case .running = items[index].state
        else { return }
        items[index].state = .running(progress)
        publish()
    }

    private func finish(_ recordingId: Int64, state: JobState) {
        if let index = items.firstIndex(where: { $0.recordingId == recordingId }) {
            items[index].state = state
        }
        runningId = nil
        currentTask = nil
        publish()
        // Un échec n'arrête pas le lot : on enchaîne sur le fichier suivant.
        startNextIfNeeded()
    }
}
