import Foundation

/// Processus qui fait tourner une entrée audio, tel que CoreAudio le décrit.
struct AudioInputProcess: Sendable, Hashable {
    var pid: pid_t
    var bundleID: String?
    var executablePath: String?
}

/// Relevé de l'usage des entrées audio à un instant donné.
struct InputActivity: Sendable, Equatable {
    /// Processus dont au moins un flux d'entrée tourne, Transcriber compris.
    var processes: Set<AudioInputProcess>
    /// Vrai quand un périphérique d'entrée tourne quelque part, en entrée ou en sortie.
    /// Un casque USB qui joue de la musique tourne déjà : qu'une application ouvre ensuite
    /// son micro ne change pas cette valeur, ce qui oblige à relire les processus tant
    /// qu'elle est vraie.
    var anyInputDeviceRunning: Bool
}

/// Ce que le moniteur d'appel lit du système. Le protocole sert aux tests : l'usage du micro
/// par un autre processus ne se provoque pas sans ouvrir un micro.
protocol InputActivitySource: AnyObject, Sendable {
    /// Faux quand le système ne dit pas quel processus utilise une entrée.
    var isAvailable: Bool { get }
    /// Relevé courant, ou nil si le système ne répond pas (service audio qui redémarre).
    func snapshot() -> InputActivity?
    /// Appelle `onChange` sur `queue` à chaque changement susceptible de modifier le relevé.
    func startObserving(on queue: DispatchQueue, onChange: @escaping @Sendable () -> Void)
    func stopObserving()
}

/// Décide qu'un appel commence ou s'achève, d'après les processus qui tiennent une entrée.
///
/// L'ancien moniteur lisait l'état « le micro tourne quelque part », processus courant
/// compris. Pendant la capture, c'était Transcriber lui-même qui le faisait tourner : la fin
/// de l'appel ne se voyait jamais et l'enregistrement continuait avec la pièce, les
/// conversations et les appels suivants. Seuls comptent donc les autres processus, et la
/// décision se prend ici, sans matériel, pour être vérifiable.
struct CallActivityDetector: Sendable {

    enum Event: Sendable, Equatable {
        case callStarted
        case callEnded
    }

    /// Ce qui désigne Transcriber parmi les processus.
    struct Identity: Sendable, Equatable {
        var processIdentifier: pid_t
        /// Paquet de l'application. La commande `transcriber` qu'il embarque, et le serveur
        /// MCP qui passe par elle, ne sont pas un appel.
        var bundlePath: String?

        static var current: Identity {
            let bundle = Bundle.main.bundlePath
            return Identity(
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                bundlePath: bundle.hasSuffix(".app") ? bundle : nil)
        }
    }

    /// Services d'Apple qui peuvent porter un appel : FaceTime et son démon de conférence,
    /// `callservicesd` (appels de l'iPhone relayés sur le Mac), l'app Téléphone, la recopie de
    /// l'iPhone et Safari. Les identifiants ont été relevés sur macOS 27. Les autres services
    /// d'Apple (Siri, la dictée, la reconnaissance des sons, `replayd` qui sert
    /// ScreenCaptureKit) ne portent pas d'appel : qu'ils tiennent une entrée ne signale pas
    /// une réunion.
    static let appleCallServices: Set<String> = [
        "com.apple.FaceTime", "com.apple.avconferenced", "com.apple.TelephonyUtilities",
        "com.apple.mobilephone", "com.apple.ScreenContinuity", "com.apple.Safari",
    ]

    /// Safari et les applications bâties sur WebKit peuvent capter le micro hors de
    /// l'application, dans un processus WebKit (`com.apple.WebKit.GPU` et ses voisins) : tous
    /// comptent.
    static let webKitPrefix = "com.apple.WebKit."

    private enum Phase: Sendable, Equatable {
        case idle
        case starting(since: Date)
        case active
        case ending(since: Date)
    }

    let identity: Identity
    /// Un usage plus bref (test du micro, requête vocale) ne déclenche rien.
    let startDelay: TimeInterval
    /// Une application d'appel peut relâcher l'entrée un instant, par exemple en changeant de
    /// périphérique : arrêter au premier relâchement couperait la réunion en plusieurs
    /// fichiers. Au-delà, l'appel est fini et la pièce n'a pas à être enregistrée.
    let stopDelay: TimeInterval
    private var phase: Phase = .idle
    /// Processus qui tenaient déjà l'entrée au premier relevé. Ils sont ignorés jusqu'à ce
    /// qu'ils la rendent : un service qui écoute en permanence ne doit pas passer pour un
    /// appel sans fin, et un appel déjà commencé à l'activation n'est pas pris en route, comme
    /// avec l'ancien moniteur.
    private var baseline: Set<pid_t>?

    init(identity: Identity, startDelay: TimeInterval, stopDelay: TimeInterval) {
        self.identity = identity
        self.startDelay = startDelay
        self.stopDelay = stopDelay
    }

    /// Vrai entre `callStarted` et `callEnded`.
    var isCallActive: Bool {
        switch phase {
        case .active, .ending: return true
        case .idle, .starting: return false
        }
    }

    /// Vrai tant qu'une décision attend son délai : le relevé doit alors être relu même si
    /// rien ne le signale.
    var isPending: Bool {
        switch phase {
        case .starting, .ending: return true
        case .idle, .active: return false
        }
    }

    /// Instant où rappeler `update` pour trancher une décision en attente.
    var nextDeadline: Date? {
        switch phase {
        case .starting(let since): return since.addingTimeInterval(startDelay)
        case .ending(let since): return since.addingTimeInterval(stopDelay)
        case .idle, .active: return nil
        }
    }

    /// Vrai quand le processus peut porter un appel.
    static func countsAsCall(_ process: AudioInputProcess, identity: Identity) -> Bool {
        if process.pid == identity.processIdentifier { return false }
        if let bundlePath = identity.bundlePath, let path = process.executablePath,
            path.hasPrefix(bundlePath + "/")
        {
            return false
        }
        guard let bundleID = process.bundleID, bundleID.hasPrefix("com.apple.") else {
            return true
        }
        return appleCallServices.contains(bundleID) || bundleID.hasPrefix(webKitPrefix)
    }

    mutating func update(_ processes: Set<AudioInputProcess>, at now: Date) -> Event? {
        let callers = Set(
            processes.filter { Self.countsAsCall($0, identity: identity) }.map(\.pid))
        let ignored = (baseline ?? callers).intersection(callers)
        baseline = ignored
        let inUse = !callers.subtracting(ignored).isEmpty

        switch phase {
        case .idle:
            guard inUse else { return nil }
            phase = .starting(since: now)
            return settle(now)
        case .starting:
            guard inUse else {
                phase = .idle
                return nil
            }
            return settle(now)
        case .active:
            guard !inUse else { return nil }
            phase = .ending(since: now)
            return settle(now)
        case .ending:
            guard !inUse else {
                phase = .active
                return nil
            }
            return settle(now)
        }
    }

    /// Tranche une décision en attente dont le délai est écoulé.
    private mutating func settle(_ now: Date) -> Event? {
        switch phase {
        case .starting(let since) where now.timeIntervalSince(since) >= startDelay:
            phase = .active
            return .callStarted
        case .ending(let since) where now.timeIntervalSince(since) >= stopDelay:
            phase = .idle
            return .callEnded
        default:
            return nil
        }
    }
}
