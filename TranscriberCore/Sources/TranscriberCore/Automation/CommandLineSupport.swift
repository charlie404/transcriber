import Darwin
import Foundation
import GRDB

// Logique de `transcriber` qui se teste : ce qui vit dans la cible de l'exécutable n'est
// accessible à aucun test.

// MARK: - Fichiers déjà en bibliothèque

/// Ce que `transcriber transcribe` fait d'un fichier qu'il trouve déjà en bibliothèque.
///
/// Relancer la commande sur un dossier auquel on vient d'ajouter un fichier retranscrivait
/// aussi tous les anciens, et le remplacement du document effaçait les noms de locuteurs,
/// les réattributions et les corrections de texte faits dans l'application, sans un mot.
public enum BatchTranscriptionDecision: Sendable, Equatable {
    /// Fichier neuf ou traitement interrompu avant d'avoir produit un document : il est
    /// traité, en reprenant les étapes déjà faites.
    case transcribe
    /// Fichier déjà transcrit : sa transcription est rendue telle quelle.
    case keepExisting
    /// Traitement inachevé sur un fichier qui porte déjà un document : celui-ci est rendu
    /// tel quel.
    case keepUnfinished
    /// Fichier qui porte un document que l'utilisateur demande de retraiter (`--force`).
    case retranscribe

    /// - Parameter existing: document en bibliothèque, nil pour un fichier qui vient
    ///   d'entrer.
    ///
    /// L'état seul ne suffit pas : un retraitement tué en cours de route laisse un
    /// enregistrement « en cours » dont le document d'avant, corrections comprises, est
    /// intact. Le retraiter parce qu'il n'est pas « terminé » effaçait ces corrections à la
    /// relance suivante. Tout document déjà écrit est donc gardé sauf demande explicite :
    /// seules les corrections de locuteurs laissent une trace, une correction de texte n'en
    /// laisse aucune.
    public static func decide(
        for recording: Recording, existing: TranscriptDocument?, force: Bool
    ) -> BatchTranscriptionDecision {
        if recording.status == .done { return force ? .retranscribe : .keepExisting }
        guard let existing, !existing.segments.isEmpty else { return .transcribe }
        return force ? .retranscribe : .keepUnfinished
    }
}

/// Corrections manuelles repérables dans un document, que le retraiter remplacerait.
///
/// Le schéma ne marque pas encore les segments retouchés : seuls les locuteurs nommés et
/// ceux nés d'une scission laissent une trace lisible.
public struct ManualCorrections: Sendable, Equatable {
    /// Locuteurs nommés, à la main, par `identify --apply` ou par la bibliothèque de voix.
    public var namedSpeakers: [String]
    /// Locuteurs créés en scindant un autre locuteur.
    public var splitSpeakers: Int

    public var isEmpty: Bool { namedSpeakers.isEmpty && splitSpeakers == 0 }

    public static let none = ManualCorrections(namedSpeakers: [], splitSpeakers: 0)

    public static func detect(in document: TranscriptDocument) -> ManualCorrections {
        ManualCorrections(
            namedSpeakers: document.speakers.filter(\.isNamed).map(\.displayName),
            splitSpeakers: document.speakers.filter { $0.engineLabel.contains("-split-") }.count)
    }

    /// Phrase anglaise pour la ligne de commande.
    public var commandLineDescription: String {
        var parts: [String] = []
        if !namedSpeakers.isEmpty {
            parts.append(
                "\(namedSpeakers.count) named speaker(s) (\(namedSpeakers.joined(separator: ", ")))")
        }
        if splitSpeakers > 0 { parts.append("\(splitSpeakers) split speaker(s)") }
        return parts.joined(separator: ", ")
    }
}

public enum BatchTranscription {

    /// Remet un document complet dans son état d'avant quand son retraitement échoue.
    ///
    /// Le traitement écrit le nouveau modèle et l'état « en cours » avant tout travail, puis
    /// « échec » : un document complet passait pour raté et annonçait un modèle qui n'avait
    /// rien produit, alors que sa transcription d'origine était intacte. La restauration
    /// n'a lieu que si les segments n'ont pas changé, sinon le document n'est plus celui
    /// d'avant et l'état d'échec dit vrai.
    ///
    /// - Returns: vrai quand l'état d'avant a été rétabli.
    @discardableResult
    public static func restoreAfterFailedRetranscription(
        _ previous: Recording, segmentIds: [Int64], store: LibraryStore
    ) throws -> Bool {
        guard let id = previous.id else { return false }
        let expected = Set(segmentIds)
        return try store.database.write { db in
            try restore(previous, recordingId: id, segmentIds: expected, in: db)
        }
    }

    /// Lecture des segments et écriture de l'état dans la même transaction : un traitement
    /// qui remplacerait le document entre les deux ne doit pas recevoir l'état d'avant.
    ///
    /// La langue fait partie de ce qui est rétabli : l'étape de transcription l'écrit avant
    /// que le document ne soit remplacé, et une langue imposée par `--language` serait
    /// restée sur un document transcrit dans une autre.
    static func restore(
        _ previous: Recording, recordingId: Int64, segmentIds: Set<Int64>, in db: Database
    ) throws -> Bool {
        guard var row = try Recording.fetchOne(db, key: recordingId) else { return false }
        let current = try Int64.fetchSet(
            db, Segment.filter(Column("recordingId") == recordingId).select(Column("id")))
        guard current == segmentIds else { return false }
        row.status = previous.status
        row.stage = previous.stage
        row.language = previous.language
        row.asrModel = previous.asrModel
        row.diarizationModel = previous.diarizationModel
        row.errorMessage = previous.errorMessage
        try row.update(
            db,
            columns: ["status", "stage", "language", "asrModel", "diarizationModel", "errorMessage"])
        return true
    }

    /// Remet en ordre un enregistrement dont le traitement est abandonné en cours de route.
    ///
    /// - Parameter previous: document d'avant un retraitement, nil pour un premier
    ///   traitement.
    static func settleInterruption(
        recordingId: Int64, previous: (recording: Recording, segmentIds: Set<Int64>)?,
        in db: Database
    ) throws -> TranscriptionInterruptGuard.Outcome {
        if let previous,
            try restore(
                previous.recording, recordingId: recordingId, segmentIds: previous.segmentIds,
                in: db)
        {
            return .restored
        }
        // « Annulé » plutôt que « en cours » : l'application propose de reprendre au
        // lancement suivant tout ce qui est resté « en cours », comme après une coupure.
        guard var row = try Recording.fetchOne(db, key: recordingId), row.status == .processing
        else { return .untouched }
        row.status = .cancelled
        try row.update(db, columns: ["status"])
        // Un document déjà écrit est gardé par la relance ordinaire : c'est `--force` qui
        // termine le traitement, et le message doit le dire.
        let written = try Segment.filter(Column("recordingId") == recordingId).fetchCount(db) > 0
        return written ? .cancelledAfterWriting : .cancelled
    }
}

// MARK: - Arrêt d'une transcription

/// Arrêt de `transcriber transcribe` par Ctrl-C, `kill` ou la fermeture du terminal.
///
/// Sans gestionnaire, le signal tuait le processus en plein traitement : l'enregistrement
/// restait « en cours » sous le nom du nouveau modèle, l'application proposait de le
/// reprendre, et la relance suivante le retranscrivait, effaçant les corrections que le
/// retraitement forcé venait d'annoncer. Le signal est donc détourné : l'enregistrement en
/// cours est remis en ordre (son état d'avant si son document est intact, « annulé »
/// sinon), puis le processus s'arrête.
///
/// La remise en ordre et l'arrêt ont lieu sans relâcher la base : le traitement continue
/// sur d'autres fils pendant ce temps, et une écriture glissée entre les deux remplacerait
/// le document qu'on vient de déclarer intact.
public final class TranscriptionInterruptGuard: @unchecked Sendable {

    public enum Outcome: Sendable, Equatable {
        /// Le document d'avant est intact : l'enregistrement retrouve son état d'avant.
        case restored
        /// Arrêt avant que le document ne soit écrit, traitement marqué annulé : la relance
        /// reprend les étapes déjà faites.
        case cancelled
        /// Arrêt après l'écriture du nouveau document, avant la fin du traitement
        /// (bibliothèque de voix, export de note, scripts) : traitement marqué annulé.
        case cancelledAfterWriting
        /// Rien n'était en cours, ou le traitement venait de se terminer.
        case untouched
    }

    /// - Parameters: le signal reçu, la remise en ordre faite, le titre de l'enregistrement
    ///   en cours.
    public typealias Handler = @Sendable (Int32, Outcome, String?) -> Void

    private struct Current {
        let recordingId: Int64
        let title: String
        let previous: (recording: Recording, segmentIds: Set<Int64>)?
    }

    private let store: LibraryStore
    private let signals: [Int32]
    private let redirection = SignalRedirection()
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.transcription-stop")
    private let lock = NSLock()
    private var current: Current?
    private var handler: Handler?
    private var interrupted = false

    public init(store: LibraryStore, signals: [Int32] = [SIGINT, SIGTERM, SIGHUP]) {
        self.store = store
        self.signals = signals
    }

    deinit { redirection.restore() }

    /// - Parameter onInterrupt: appelé une seule fois, base tenue, après la remise en ordre.
    ///   Il termine le processus : la base reste ainsi tenue jusqu'au bout. Il ne doit pas
    ///   écrire en base, l'accès en écriture n'étant pas réentrant.
    public func arm(onInterrupt: @escaping Handler) {
        lock.withLock { handler = onInterrupt }
        redirection.redirect(signals, queue: queue) { [weak self] signalNumber in
            self?.interrupt(signalNumber)
        }
    }

    public func disarm() {
        redirection.restore()
        lock.withLock { handler = nil }
    }

    /// Désigne l'enregistrement que le traitement va modifier.
    ///
    /// - Parameter previous: document d'avant un retraitement, nil pour un premier
    ///   traitement.
    public func begin(recordingId: Int64, title: String, previous: TranscriptDocument?) {
        let snapshot = previous.map { ($0.recording, Set($0.segments.compactMap(\.id))) }
        lock.withLock {
            current = Current(recordingId: recordingId, title: title, previous: snapshot)
        }
    }

    public func end() {
        lock.withLock { current = nil }
    }

    private func interrupt(_ signalNumber: Int32) {
        // Un second signal agit aussitôt : une remise en ordre bloquée, par une base que
        // l'application tient par exemple, reste interruptible.
        redirection.releaseToDefault()
        let (current, handler): (Current?, Handler?) = lock.withLock {
            guard !interrupted else { return (nil, nil) }
            interrupted = true
            return (self.current, self.handler)
        }
        guard let handler else { return }
        var delivered = false
        do {
            try store.database.writer.writeWithoutTransaction { db in
                var outcome = Outcome.untouched
                if let current {
                    try db.inTransaction {
                        outcome = try BatchTranscription.settleInterruption(
                            recordingId: current.recordingId, previous: current.previous, in: db)
                        return .commit
                    }
                }
                delivered = true
                handler(signalNumber, outcome, current?.title)
            }
        } catch {
            // La base ne répond pas : rien n'a été écrit, l'arrêt a lieu quand même.
        }
        if !delivered { handler(signalNumber, .untouched, current?.title) }
    }
}

// MARK: - Signaux détournés

/// Détourne des signaux vers une source dispatch le temps d'un travail, puis rend à chacun
/// son traitement d'avant.
///
/// Un signal ignoré au lancement le reste : `nohup` ignore SIGHUP pour qu'un traitement
/// survive à la fermeture du terminal, et un shell sans contrôle des tâches ignore SIGINT
/// chez les commandes qu'il lance en arrière-plan. Les détourner quand même défairait ce
/// que l'utilisateur a demandé.
final class SignalRedirection: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [DispatchSourceSignal] = []
    private var previous: [(signal: Int32, handler: sig_t?)] = []

    func redirect(
        _ signals: [Int32], queue: DispatchQueue, handler: @escaping @Sendable (Int32) -> Void
    ) {
        for signalNumber in signals {
            let old: sig_t? = signal(signalNumber, SIG_IGN)
            if Self.isIgnored(old) { continue }
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
            source.setEventHandler { handler(signalNumber) }
            source.resume()
            lock.withLock {
                sources.append(source)
                previous.append((signalNumber, old))
            }
        }
    }

    /// Rend aux signaux détournés leur effet ordinaire, sans cesser de les écouter.
    func releaseToDefault() {
        for entry in lock.withLock({ previous }) { signal(entry.signal, SIG_DFL) }
    }

    func restore() {
        let (sources, previous) = lock.withLock {
            defer {
                self.sources.removeAll()
                self.previous.removeAll()
            }
            return (self.sources, self.previous)
        }
        sources.forEach { $0.cancel() }
        // SIG_DFL vaut nil côté Swift : il doit être rendu tel quel, sinon le signal
        // resterait ignoré une fois le travail fini.
        for entry in previous { signal(entry.signal, entry.handler) }
    }

    /// SIG_IGN est un pointeur de fonction conventionnel (1), sans égalité en Swift.
    static func isIgnored(_ handler: sig_t?) -> Bool {
        unsafeBitCast(handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }
}

// MARK: - Fin d'une capture

/// Attend la fin d'une capture lancée en ligne de commande : la durée demandée, la touche
/// Entrée, ou un signal d'arrêt.
///
/// Ctrl-C est le réflexe pour arrêter un programme dans un terminal. Sans gestionnaire, il
/// tuait le processus avant que l'en-tête du WAV ne soit écrit : le fichier paraissait vide
/// aux lecteurs et n'entrait pas en bibliothèque. Le signal est donc détourné le temps de
/// la capture et termine l'attente comme le ferait Entrée ; un second Ctrl-C retrouve son
/// effet ordinaire, pour qu'un arrêt bloqué reste interruptible.
///
/// La durée est tenue sans marge : l'attente ordinaire laisse au système une tolérance d'un
/// dixième, plafonnée à une minute, et `--seconds 600` enregistrait jusqu'à onze minutes.
public final class CaptureStopWaiter: @unchecked Sendable {

    public enum Reason: Sendable, Equatable {
        case elapsed
        case returnKey
        case signal(Int32)
    }

    private let signals: [Int32]
    private let queue = DispatchQueue(label: "com.boldhouse.transcriber.capture-stop")
    private let lock = NSLock()
    private let redirection = SignalRedirection()
    private var timer: DispatchSourceTimer?
    private var reason: Reason?
    private var continuation: CheckedContinuation<Reason, Never>?

    public init(signals: [Int32] = [SIGINT, SIGTERM]) {
        self.signals = signals
    }

    deinit {
        timer?.cancel()
        redirection.restore()
    }

    /// Détourne les signaux d'arrêt. À appeler avant de démarrer la capture : un Ctrl-C
    /// reçu pendant le démarrage terminera l'attente dès qu'elle commencera.
    public func arm() {
        redirection.redirect(signals, queue: queue) { [weak self] signalNumber in
            signal(signalNumber, SIG_DFL)
            self?.finish(.signal(signalNumber))
        }
    }

    /// Rend aux signaux leur traitement d'avant `arm()`.
    public func disarm() {
        redirection.restore()
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }

    /// - Parameter seconds: durée de la capture ; nil attend la touche Entrée.
    public func wait(seconds: Double?) async -> Reason {
        await withCheckedContinuation { continuation in
            let ready: Reason? = lock.withLock {
                if let reason { return reason }
                self.continuation = continuation
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
                return
            }
            if let seconds {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                // Au-delà de ce que compte un entier de nanosecondes (292 ans), la
                // conversion piégeait en pleine capture et le WAV restait sans en-tête :
                // une durée pareille revient à attendre Entrée ou Ctrl-C.
                let nanoseconds = seconds * 1_000_000_000
                timer.schedule(
                    deadline: nanoseconds < 9.2e18
                        ? .now() + .nanoseconds(Int(nanoseconds)) : .distantFuture,
                    leeway: .nanoseconds(0))
                timer.setEventHandler { [weak self] in self?.finish(.elapsed) }
                lock.withLock { self.timer = timer }
                timer.resume()
            } else {
                // `readLine` bloque son fil : il vit à part, et un signal peut terminer
                // l'attente sans lui. La fin du programme emporte ce fil.
                Thread.detachNewThread { [weak self] in
                    _ = readLine()
                    self?.finish(.returnKey)
                }
            }
        }
    }

    private func finish(_ reason: Reason) {
        let continuation: CheckedContinuation<Reason, Never>? = lock.withLock {
            guard self.reason == nil else { return nil }
            self.reason = reason
            let pending = self.continuation
            self.continuation = nil
            return pending
        }
        continuation?.resume(returning: reason)
    }
}

// MARK: - Captures en bibliothèque

extension Recording {

    /// Ligne de bibliothèque d'une capture qui vient de se terminer.
    ///
    /// L'empreinte est ce qui fait reconnaître le fichier comme un doublon : sans elle,
    /// `transcribe` sur le chemin affiché par `record` créait une seconde entrée, et la
    /// première restait en attente pour toujours. La date est celle du début de la prise
    /// de son, pas celle de l'insertion, qui suit la fin de la capture.
    public static func capture(
        at url: URL, duration: Double, startedAt: Date?, channelMode: ChannelMode
    ) -> Recording {
        Recording(
            sourcePath: url.path,
            checksum: try? AudioNormalizer.quickChecksum(of: url),
            title: url.deletingPathExtension().lastPathComponent,
            duration: duration,
            mediaKind: .audio,
            fileFormat: "wav",
            recordedAt: startedAt,
            channelMode: channelMode)
    }
}

/// Reprise des captures abandonnées depuis la ligne de commande.
public enum CaptureRecovery {

    public struct Restored: Sendable {
        public let recording: Recording
        /// Vrai quand la capture était déjà en bibliothèque : seul son marqueur est retiré.
        public let alreadyInLibrary: Bool
    }

    /// Verse en bibliothèque les captures qu'un plantage ou un arrêt brutal a laissées sans
    /// ligne en base. Une capture déjà présente, retrouvée par son empreinte, n'est pas
    /// insérée une seconde fois.
    public static func restoreAll(in workspace: Workspace, store: LibraryStore) throws
        -> [Restored]
    {
        var restored: [Restored] = []
        for pending in RecordingRecovery.pendingRecoveries(in: workspace) {
            let recording = Recording.capture(
                at: pending.audioURL, duration: pending.duration,
                startedAt: pending.marker.startedAt,
                channelMode: pending.marker.isChannelSeparated ? .separatedSources : .mixed)
            if let checksum = recording.checksum,
                let existing = try store.recordingByChecksum(checksum)
            {
                clearMarkers(of: pending)
                restored.append(Restored(recording: existing, alreadyInLibrary: true))
                continue
            }
            let inserted = try store.insert(recording)
            clearMarkers(of: pending)
            restored.append(Restored(recording: inserted, alreadyInLibrary: false))
        }
        return restored
    }

    /// Retire le marqueur trouvé dans `Recordings/` et, pour une capture écrite ailleurs,
    /// celui que la session a posé à côté du fichier.
    ///
    /// Sans ce second retrait, un fichier `.recording-session` restait dans le dossier de
    /// l'utilisateur après la reprise, hors de l'espace de travail. Il n'est retiré que
    /// s'il désigne bien la même capture et que son processus est mort : un marqueur
    /// d'une capture en cours au même endroit n'est pas à nous.
    static func clearMarkers(of pending: RecordingRecovery.Pending) {
        RecordingRecovery.clearMarker(pending)
        let sideMarker = RecordingRecovery.markerURL(forAudio: pending.audioURL)
        guard sideMarker.standardizedFileURL != pending.markerURL.standardizedFileURL,
            let data = try? Data(contentsOf: sideMarker),
            let marker = try? JSONDecoder().decode(RecordingRecovery.Marker.self, from: data),
            marker.audioURL.standardizedFileURL.path == pending.audioURL.standardizedFileURL.path,
            !isRunning(marker.processIdentifier)
        else { return }
        try? FileManager.default.removeItem(at: sideMarker)
    }

    private static func isRunning(_ processIdentifier: Int32) -> Bool {
        guard processIdentifier > 0 else { return false }
        return kill(processIdentifier, 0) == 0 || errno == EPERM
    }

    /// Pose dans `Recordings/` un marqueur qui désigne une capture écrite ailleurs.
    ///
    /// La session pose son marqueur à côté du fichier, mais la reprise ne parcourt que
    /// `Recordings/` : une capture dirigée vers un autre dossier puis interrompue n'était
    /// jamais proposée. Ce second marqueur porte le chemin absolu et suffit à la retrouver.
    ///
    /// - Returns: l'adresse du marqueur, à retirer à la fin normale de la capture ; nil quand
    ///   la capture vit déjà dans `Recordings/`.
    @discardableResult
    public static func beginPointer(
        to audio: URL, in workspace: Workspace, sources: CaptureSources,
        startedAt: Date = Date(),
        processIdentifier: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> URL? {
        let folder = workspace.recordingsDirectory.standardizedFileURL.path
        guard audio.deletingLastPathComponent().standardizedFileURL.path != folder else {
            return nil
        }
        let marker = RecordingRecovery.Marker(
            audioPath: audio.standardizedFileURL.path, startedAt: startedAt,
            processIdentifier: processIdentifier, isChannelSeparated: sources.isStereoSplit,
            hasMicrophone: sources.microphone, hasSystemAudio: sources.systemAudio)
        let url = RecordingRecovery.markerURL(
            forAudio: workspace.recordingsDirectory.appendingPathComponent(
                "transcriber-\(UUID().uuidString).wav"))
        guard let data = try? JSONEncoder().encode(marker) else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: workspace.recordingsDirectory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            // Mieux vaut enregistrer sans filet que refuser d'enregistrer.
            return nil
        }
    }

    public static func endPointer(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Sortie d'erreur muette

/// Rend la sortie d'erreur muette le temps d'un travail, pour `--quiet`.
///
/// FluidAudio écrit ses journaux sur la sortie d'erreur sans condition, et son code ne doit
/// pas être modifié : c'est le descripteur lui-même qui est détourné vers /dev/null, puis
/// rétabli avant que le programme n'écrive ses propres erreurs.
///
/// Le verrou tient parce qu'un arrêt par signal rétablit la sortie depuis un autre fil,
/// pour dire ce qu'il a fait de l'enregistrement en cours.
public final class StandardErrorSilencer: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: Int32 = -1

    public init() {}

    deinit { restore() }

    public func silence() {
        lock.withLock {
            guard saved < 0 else { return }
            fflush(stderr)
            let null = open("/dev/null", O_WRONLY)
            guard null >= 0 else { return }
            saved = dup(STDERR_FILENO)
            dup2(null, STDERR_FILENO)
            close(null)
        }
    }

    public func restore() {
        lock.withLock {
            guard saved >= 0 else { return }
            fflush(stderr)
            dup2(saved, STDERR_FILENO)
            close(saved)
            saved = -1
        }
    }
}

// MARK: - Messages et progression

/// Textes que `transcriber` écrit sur la sortie d'erreur, en anglais comme toute la CLI.
public enum CommandLineOutput {

    /// Message d'une erreur, complété quand un modèle manque : le téléchargement est coupé
    /// par défaut, et l'erreur seule ne disait pas comment l'obtenir.
    public static func describe(_ error: Error, downloadsAllowed: Bool) -> String {
        var message = error.localizedDescription
        // Le message d'un modèle absent renvoie aux réglages de l'application : la ligne de
        // commande donne les siens, avec l'identifiant à installer.
        if let failure = error as? TranscriberError,
            case .modelNotInstalled(let name, let id) = failure
        {
            return "The model “\(name)” is not installed."
                + "\nInstall it with `transcriber models install \(id)`"
                + (downloadsAllowed ? "." : ", or pass --allow-downloads.")
        }
        if let failure = error as? TranscriberError, case .modelUnavailable = failure,
            !downloadsAllowed
        {
            message +=
                "\nInstall it with `transcriber models install <id>` (see `transcriber models`),"
                + " or pass --allow-downloads."
        }
        return message
    }

    /// Ligne de progression, sans retour chariot.
    public static func progressLine(for progress: PipelineProgress) -> String {
        let label: String
        switch progress.step {
        case .preparing: label = "preparing"
        case .extracting: label = "extracting audio"
        case .diarizing: label = "diarizing"
        case .transcribing: label = "transcribing"
        case .merging: label = "merging"
        case .finishing: label = "finishing"
        }
        var shown = (label: label, fraction: progress.overall)
        // Le téléchargement des modèles précède le traitement et a son propre avancement :
        // sans lui, la ligne restait sur « preparing 0 % » le temps de plusieurs centaines de Mo.
        if progress.activity == .downloadingModels {
            shown = ("downloading models", progress.activityFraction ?? 0)
        }
        let padded = shown.label.padding(toLength: 18, withPad: " ", startingAt: 0)
        return String(format: "  %@ %3.0f %%", padded, shown.fraction * 100)
    }
}
