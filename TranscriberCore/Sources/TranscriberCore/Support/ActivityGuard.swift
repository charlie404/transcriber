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

    /// Jeton à relâcher pour rendre la machine à sa veille.
    ///
    /// `release()` est idempotent et `deinit` sert de filet : un chemin de sortie oublié
    /// laisserait sinon le Mac éveillé jusqu'à la fermeture de l'application, défaut aussi
    /// silencieux que celui qu'on corrige.
    public final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var activity: NSObjectProtocol?

        init(activity: NSObjectProtocol) {
            self.activity = activity
        }

        public func release() {
            lock.lock()
            let held = activity
            activity = nil
            lock.unlock()
            guard let held else { return }
            ProcessInfo.processInfo.endActivity(held)
            ActivityGuard.decrement()
        }

        deinit { release() }
    }

    /// Compteur partagé. Swift 6 refuse une variable statique mutable : l'état vit donc dans
    /// une instance immuable qui protège elle-même son compte.
    private final class Counter: @unchecked Sendable {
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

    /// Retient la machine éveillée jusqu'au relâchement du jeton rendu.
    ///
    /// Les appels s'empilent sans se gêner : une relance de diarisation pendant un traitement,
    /// ou plusieurs fichiers en file, posent chacun leur activité.
    public static func hold(_ reason: Reason) -> Token {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: reason.rawValue)
        counter.increment()
        return Token(activity: activity)
    }

    /// Nombre de jetons vivants. Sert aux tests : la fuite d'un jeton ne se voit pas autrement
    /// depuis le processus lui-même.
    public static var activeCount: Int { counter.count }

    fileprivate static func decrement() { counter.decrement() }
}
