import Foundation

/// Empêche le Mac de s'endormir pendant un travail long, et le sait défaire à coup sûr.
///
/// Sans cela, une file de fichiers longs lancée sur un portable s'arrête dès que l'écran
/// s'éteint puis que la machine s'endort, et reprend au réveil sans rien dire : le
/// mécanisme de reprise après coupure survit à l'interruption, il ne l'empêche pas. Le
/// travail promis « lancez et revenez » devient une panne muette.
///
/// `beginActivity` est préféré à `IOPMAssertionCreateWithName` : il couvre du même appel la
/// veille système, l'App Nap et la terminaison automatique (que `NSSupportsAutomaticTermination`
/// laisse active, y compris en mode barre des menus sans fenêtre), il ne demande pas de lier
/// IOKit, et l'activité disparaît avec le processus. macOS ne la révoque jamais de lui-même,
/// contrairement au verrou d'un navigateur relâché quand l'onglet passe à l'arrière-plan :
/// il n'y a donc rien à ré-acquérir, seulement à relâcher.
///
/// L'écran, lui, n'est pas retenu. Un entretien de deux heures écran allumé vide la batterie,
/// et le capot fermé endort la machine quoi qu'il arrive.
public final class ActivityGuard: @unchecked Sendable {

    /// Motif affiché par `pmset -g assertions` et le Moniteur d'activité. Destiné à des
    /// programmes et à un diagnostic, donc en anglais et jamais localisé.
    public enum Reason: String, Sendable, CaseIterable {
        case recording = "Transcriber: recording in progress"
        case processing = "Transcriber: transcription in progress"
        case downloading = "Transcriber: downloading a model"
    }

    /// Ce qui oblige l'application à rester ouverte alors qu'aucune fenêtre ne la montre.
    ///
    /// Avec `NSSupportsAutomaticTermination`, macOS s'autorise à quitter de lui-même une
    /// application sans fenêtre visible, et rien ne retenait celle-ci au repos. Si cela
    /// arrivait pendant l'attente d'un appel ou la surveillance d'un dossier, l'icône
    /// disparaîtrait et la réunion suivante ne serait pas enregistrée, sans un message.
    /// Motifs en anglais, pour les outils de diagnostic.
    public enum KeepAliveReason: String, Sendable, CaseIterable {
        case callWatch = "Transcriber: waiting for a call to record"
        case folderWatch = "Transcriber: watching a folder for new files"
    }

    /// Jeton à relâcher pour rendre la machine à sa veille.
    ///
    /// `release()` est idempotent et `deinit` sert de filet : un chemin de sortie oublié
    /// laisserait sinon le Mac éveillé jusqu'à la fermeture de l'application, défaut aussi
    /// silencieux que celui qu'on corrige.
    public final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var activity: NSObjectProtocol?
        private let counter: Counter

        fileprivate init(activity: NSObjectProtocol, counter: Counter) {
            self.activity = activity
            self.counter = counter
        }

        public func release() {
            lock.lock()
            let held = activity
            activity = nil
            lock.unlock()
            guard let held else { return }
            ProcessInfo.processInfo.endActivity(held)
            counter.decrement()
        }

        deinit { release() }
    }

    /// Compteur partagé. Swift 6 refuse une variable statique mutable : l'état vit donc dans
    /// une instance immuable qui protège elle-même son compte.
    fileprivate final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var held = 0

        func increment() {
            lock.lock()
            held += 1
            lock.unlock()
        }

        func decrement() {
            lock.lock()
            held = max(0, held - 1)
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return held
        }
    }

    private static let counter = Counter()
    private static let keepAliveCounter = Counter()

    /// Options d'une activité qui retient la machine éveillée.
    ///
    /// `.userInitiated` comprend déjà la désactivation des terminaisons automatique et
    /// soudaine ; elles sont nommées quand même, parce qu'une capture tuée par le système
    /// laisserait un fichier ouvert, et que cette garantie ne doit pas dépendre de la
    /// composition d'un masque qu'on ne relit pas.
    public static let holdOptions: ProcessInfo.ActivityOptions = [
        .userInitiated, .automaticTerminationDisabled, .suddenTerminationDisabled,
    ]

    /// Retient la machine éveillée jusqu'au relâchement du jeton rendu.
    ///
    /// Les appels s'empilent sans se gêner : une relance de diarisation pendant un traitement,
    /// ou plusieurs fichiers en file, posent chacun leur activité.
    public static func hold(_ reason: Reason) -> Token {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: holdOptions, reason: reason.rawValue)
        counter.increment()
        return Token(activity: activity, counter: counter)
    }

    /// Empêche macOS de quitter l'application de lui-même jusqu'au relâchement du jeton.
    ///
    /// Seule la terminaison automatique est suspendue : ni la veille ni l'App Nap ne sont
    /// retenues, une attente de plusieurs jours ne doit rien coûter à la batterie.
    /// L'activité équivaut à `disableAutomaticTermination`, mais rend un objet qu'on ne peut
    /// pas oublier de relâcher.
    public static func keepAlive(_ reason: KeepAliveReason) -> Token {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .automaticTerminationDisabled, reason: reason.rawValue)
        keepAliveCounter.increment()
        return Token(activity: activity, counter: keepAliveCounter)
    }

    /// Nombre de jetons vivants. Sert aux tests : la fuite d'un jeton ne se voit pas autrement
    /// depuis le processus lui-même.
    public static var activeCount: Int { counter.count }

    /// Nombre de jetons de maintien en vie.
    public static var keepAliveCount: Int { keepAliveCounter.count }
}
