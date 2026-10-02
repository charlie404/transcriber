import Foundation

/// REC-06 · Détecte qu'une autre application s'est emparée du micro, signe qu'un appel
/// commence, puis qu'elle l'a rendu. Sert au mode automatique : l'enregistrement démarre et
/// s'arrête sans intervention.
///
/// Aucune écoute du son n'a lieu ici : seul l'état d'usage des entrées est observé. Le
/// gestionnaire reçoit `true` au début d'un appel et `false` à sa fin, sur une file du
/// moniteur.
public final class MicrophoneActivityMonitor: @unchecked Sendable {

    /// Ce que le système permet de surveiller.
    public enum Availability: Sendable, Equatable {
        case available
        /// macOS antérieur à 14.2, ou service audio qui ne publie pas l'usage des entrées par
        /// processus. Sans cette information, Transcriber se détecterait lui-même et
        /// n'arrêterait jamais l'enregistrement : la surveillance ne démarre pas.
        case requiresNewerSystem
    }

    public static var availability: Availability {
        CoreAudioInputActivity.isSupported ? .available : .requiresNewerSystem
    }

    /// Explication à montrer à la place du réglage quand `availability` le refuse.
    public static var unavailableMessage: String {
        NSLocalizedString(
            "callMonitor.requiresNewerSystem", bundle: .module,
            value: "Starting automatically when a call begins requires macOS 14.2 or later.",
            comment: "")
    }

    public static let startDelay: TimeInterval = 3
    public static let stopDelay: TimeInterval = 8
    /// Relecture tant qu'une entrée tourne : un micro ouvert par une application alors qu'un
    /// autre processus fait déjà tourner le périphérique ne change aucune des propriétés
    /// écoutées.
    static let pollInterval: TimeInterval = 2

    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.callmonitor")
    private let queueKey = DispatchSpecificKey<Void>()
    private let source: any InputActivitySource
    private let identity: CallActivityDetector.Identity
    private let startDelay: TimeInterval
    private let stopDelay: TimeInterval
    private let pollInterval: TimeInterval
    private let now: @Sendable () -> Date
    private let handler: @Sendable (Bool) -> Void

    // État confiné à `queue`.
    private var detector: CallActivityDetector?
    private var pollTimer: DispatchSourceTimer?
    private var deadlineTimer: DispatchSourceTimer?
    private var keepAlive: ActivityGuard.Token?

    private let stateLock = NSLock()
    private var inUse = false
    private var watching = false

    public convenience init(handler: @escaping @Sendable (Bool) -> Void) {
        self.init(source: CoreAudioInputActivity(), handler: handler)
    }

    init(
        source: any InputActivitySource,
        identity: CallActivityDetector.Identity = .current,
        startDelay: TimeInterval = MicrophoneActivityMonitor.startDelay,
        stopDelay: TimeInterval = MicrophoneActivityMonitor.stopDelay,
        pollInterval: TimeInterval = MicrophoneActivityMonitor.pollInterval,
        now: @escaping @Sendable () -> Date = { Date() },
        handler: @escaping @Sendable (Bool) -> Void
    ) {
        self.source = source
        self.identity = identity
        self.startDelay = startDelay
        self.stopDelay = stopDelay
        self.pollInterval = pollInterval
        self.now = now
        self.handler = handler
        queue.setSpecific(key: queueKey, value: ())
    }

    /// Vrai pendant un appel, entre les deux appels du gestionnaire.
    public var isInUse: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return inUse
    }

    /// Vrai quand la surveillance tourne réellement. Reste faux après `start()` sur un
    /// système qui ne la permet pas.
    public var isWatching: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return watching
    }

    public func start() {
        perform { self.startWatching() }
    }

    public func stop() {
        perform { self.stopWatching() }
    }

    deinit {
        perform { self.stopWatching() }
    }

    /// Exécute sur la file du moniteur, directement si l'on y est déjà : le gestionnaire
    /// tourne sur cette file et peut appeler `stop()`.
    private func perform(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            work()
        } else {
            queue.sync(execute: work)
        }
    }

    // MARK: - File du moniteur

    private func startWatching() {
        guard detector == nil, source.isAvailable else { return }
        detector = CallActivityDetector(
            identity: identity, startDelay: startDelay, stopDelay: stopDelay)
        // Sans fenêtre, macOS s'autorise à quitter l'application de lui-même : l'icône
        // disparaîtrait et le démarrage automatique cesserait sans un message.
        keepAlive = ActivityGuard.keepAlive(.callWatch)
        publish(watching: true)
        source.startObserving(on: queue) { [weak self] in self?.refresh() }
        refresh()
    }

    private func stopWatching() {
        guard detector != nil else { return }
        source.stopObserving()
        pollTimer?.cancel()
        pollTimer = nil
        deadlineTimer?.cancel()
        deadlineTimer = nil
        detector = nil
        keepAlive?.release()
        keepAlive = nil
        publish(watching: false, inUse: false)
    }

    /// Relit l'usage des entrées à l'instant voulu. Sert aux tests, qui maîtrisent le temps.
    func refresh(at date: Date) {
        perform { self.evaluate(at: date) }
    }

    private func refresh() {
        evaluate(at: now())
    }

    /// Relit l'usage des entrées et tranche.
    private func evaluate(at date: Date) {
        guard var detector else { return }
        guard let activity = source.snapshot() else {
            // Le service audio ne répond pas, le temps d'un redémarrage : on relira.
            schedulePolling(true)
            return
        }
        let event = detector.update(activity.processes, at: date)
        self.detector = detector
        if let event {
            let started = event == .callStarted
            publish(inUse: started)
            handler(started)
        }
        scheduleDeadline(detector.nextDeadline, from: date)
        schedulePolling(
            activity.anyInputDeviceRunning || !activity.processes.isEmpty || detector.isPending)
    }

    /// Une décision en attente se tranche à son échéance, même si plus rien ne change.
    private func scheduleDeadline(_ deadline: Date?, from date: Date) {
        deadlineTimer?.cancel()
        deadlineTimer = nil
        guard let deadline else { return }
        // Un minuteur strict n'est pas regroupé par l'économie d'énergie avec d'autres
        // réveils : l'enregistrement démarre à l'échéance, pas une dizaine de secondes après.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now() + max(0, deadline.timeIntervalSince(date)))
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        deadlineTimer = timer
    }

    private func schedulePolling(_ needed: Bool) {
        guard needed else {
            pollTimer?.cancel()
            pollTimer = nil
            return
        }
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + pollInterval, repeating: pollInterval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        pollTimer = timer
    }

    private func publish(watching: Bool? = nil, inUse: Bool? = nil) {
        stateLock.lock()
        if let watching { self.watching = watching }
        if let inUse { self.inUse = inUse }
        stateLock.unlock()
    }
}
