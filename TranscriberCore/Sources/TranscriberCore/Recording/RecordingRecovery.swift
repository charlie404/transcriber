import Foundation

/// Récupère un enregistrement que l'application n'a pas pu refermer : plantage, coupure,
/// ou simple ⌘Q pendant une capture.
///
/// Ce qui rend la récupération possible tient à une mesure : quand le processus meurt sans
/// appeler `finish()`, l'audio est déjà intégralement sur le disque, seul l'en-tête reste
/// faux. CoreAudio écrit un en-tête de 4 096 octets où `RIFF` annonce 4 088 octets et le
/// chunk `data` une longueur nulle ; le fichier paraît alors vide (`AVAudioFile` rend une
/// longueur de zéro) alors qu'il porte tout l'entretien. Rien n'est donc à sauvegarder
/// pendant la capture : il suffit de recalculer deux entiers après coup.
///
/// L'offset du chunk `data` n'est pas 44 comme dans un WAV d'école : CoreAudio intercale des
/// chunks `JUNK` et `FLLR` pour aligner ses écritures. Il faut parcourir les chunks, jamais
/// supposer une position.
public enum RecordingRecovery {

    /// Marqueur laissé pendant la capture, à côté du fichier.
    ///
    /// Il porte le PID pour distinguer un enregistrement abandonné d'un enregistrement en
    /// cours dans un autre processus (la CLI `transcriber record`, ou une seconde instance) :
    /// réparer l'en-tête d'un fichier qu'un autre processus écrit encore le corromprait.
    public struct Marker: Codable, Sendable, Hashable {
        public var audioPath: String
        public var startedAt: Date
        public var processIdentifier: Int32
        public var isChannelSeparated: Bool
        /// Vrai quand le micro faisait partie des sources, pour le libellé de la reprise.
        public var hasMicrophone: Bool
        public var hasSystemAudio: Bool

        public init(
            audioPath: String, startedAt: Date, processIdentifier: Int32,
            isChannelSeparated: Bool, hasMicrophone: Bool, hasSystemAudio: Bool
        ) {
            self.audioPath = audioPath
            self.startedAt = startedAt
            self.processIdentifier = processIdentifier
            self.isChannelSeparated = isChannelSeparated
            self.hasMicrophone = hasMicrophone
            self.hasSystemAudio = hasSystemAudio
        }

        public var audioURL: URL { URL(fileURLWithPath: audioPath) }
    }

    /// Un enregistrement abandonné, prêt à être restauré ou écarté.
    public struct Pending: Sendable, Hashable, Identifiable {
        public var id: String { markerURL.path }
        public let markerURL: URL
        public let marker: Marker
        /// Durée retrouvée après réparation de l'en-tête.
        public let duration: Double

        public var audioURL: URL { marker.audioURL }
    }

    static let markerExtension = "recording-session"

    /// Captures que ce processus écrit en ce moment, désignées par leur fichier.
    ///
    /// Le PID du marqueur ne distingue pas, dans ce processus, une capture en cours d'une
    /// capture que l'arrêt n'a pas pu refermer. Les distinguer en réécrivant le marqueur
    /// échouait dans le cas même qui rend la reprise nécessaire : sur un disque plein,
    /// l'écriture atomique (fichier temporaire puis renommage) demande de la place, et le
    /// marqueur gardait le PID du processus vivant. La liste vit donc en mémoire : rendre une
    /// capture à la reprise n'écrit plus rien sur le disque.
    private static let activeCaptures = ActiveCaptures()

    // MARK: - Marqueur

    public static func markerURL(forAudio audio: URL) -> URL {
        audio.deletingPathExtension().appendingPathExtension(markerExtension)
    }

    /// Pose le marqueur. Un échec d'écriture n'interrompt pas la capture : mieux vaut
    /// enregistrer sans filet que refuser d'enregistrer.
    public static func beginSession(_ marker: Marker) {
        if marker.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            activeCaptures.insert(marker.audioPath)
        }
        guard let data = try? JSONEncoder().encode(marker) else { return }
        try? data.write(to: markerURL(forAudio: marker.audioURL), options: .atomic)
    }

    /// Retire le marqueur : la capture s'est terminée normalement.
    public static func endSession(audio: URL) {
        activeCaptures.remove(audio.path)
        try? FileManager.default.removeItem(at: markerURL(forAudio: audio))
    }

    /// Rend à la reprise une capture que ce processus n'a pas pu refermer (échec d'écriture à
    /// l'arrêt), sans attendre le lancement suivant.
    ///
    /// Le marqueur reste tel quel sur le disque : ce processus cesse simplement de la compter
    /// parmi ses captures en cours, et le balayage la tient dès lors pour abandonnée. Un autre
    /// processus la verra abandonnée à la sortie de celui-ci.
    public static func releaseSession(audio: URL) {
        activeCaptures.remove(audio.path)
    }

    // MARK: - Balayage

    /// Enregistrements abandonnés trouvés dans l'espace de travail.
    ///
    /// Un marqueur dont le processus écrit encore est ignoré : c'est une capture en cours,
    /// pas une épave. Un marqueur sans fichier, ou dont le fichier ne porte aucune trame
    /// exploitable, est nettoyé au passage plutôt que proposé à l'utilisateur.
    public static func pendingRecoveries(in workspace: Workspace) -> [Pending] {
        let directory = workspace.recordingsDirectory
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return [] }

        var result: [Pending] = []
        for markerURL in entries where markerURL.pathExtension == markerExtension {
            guard let data = try? Data(contentsOf: markerURL),
                let marker = try? JSONDecoder().decode(Marker.self, from: data)
            else {
                try? FileManager.default.removeItem(at: markerURL)
                continue
            }
            if mayStillBeWriting(marker) { continue }

            let audio = marker.audioURL
            guard FileManager.default.fileExists(atPath: audio.path) else {
                try? FileManager.default.removeItem(at: markerURL)
                continue
            }
            let duration: Double
            do {
                duration = try repairWaveHeader(at: audio)
            } catch is TranscriberError {
                // Ni WAV ni en-tête lisible : rien qu'une reprise saurait restaurer.
                duration = 0
            } catch {
                // Fichier impossible à ouvrir ou à réécrire : disque plein, volume en lecture
                // seule, droits. L'échec dit que la réparation n'a pas pu se faire, pas que
                // l'audio manque ; tout effacer ici perdait l'enregistrement que la reprise
                // existe pour sauver. Le marqueur reste pour un prochain balayage.
                continue
            }
            guard duration > 0.5 else {
                // Un fichier réduit à son en-tête ne porte rien à restaurer.
                try? FileManager.default.removeItem(at: markerURL)
                try? FileManager.default.removeItem(at: audio)
                continue
            }
            result.append(Pending(markerURL: markerURL, marker: marker, duration: duration))
        }
        return result.sorted { $0.marker.startedAt < $1.marker.startedAt }
    }

    /// Écarte définitivement un enregistrement abandonné.
    public static func discard(_ pending: Pending) {
        try? FileManager.default.removeItem(at: pending.audioURL)
        try? FileManager.default.removeItem(at: pending.markerURL)
    }

    /// Retire le marqueur d'un enregistrement restauré : le fichier, lui, appartient
    /// désormais à la bibliothèque.
    public static func clearMarker(_ pending: Pending) {
        try? FileManager.default.removeItem(at: pending.markerURL)
    }

    // MARK: - Réparation de l'en-tête

    /// Recalcule les tailles annoncées par un WAV que personne n'a refermé, et rend la durée
    /// retrouvée en secondes.
    ///
    /// Un fichier déjà valide n'est pas réécrit : la fonction rend simplement sa durée.
    @discardableResult
    public static func repairWaveHeader(at url: URL) throws -> Double {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }

        let size = Int(try handle.seekToEnd())
        guard size > 12 else { return 0 }
        try handle.seek(toOffset: 0)
        guard let head = try handle.read(upToCount: 12), head.count == 12,
            head.prefix(4).elementsEqual(Array("RIFF".utf8)),
            head.suffix(4).elementsEqual(Array("WAVE".utf8))
        else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recovery.notAWaveFile", bundle: .module,
                    value: "This file is not a recording made by Transcriber.", comment: ""))
        }

        // Parcours des chunks : CoreAudio place `data` après JUNK, fmt et FLLR, jamais à 44.
        var offset = 12
        var dataOffset: Int?
        var declaredDataSize = 0
        var frameBytes = 0
        while offset + 8 <= size {
            try handle.seek(toOffset: UInt64(offset))
            guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
            let identifier = String(decoding: header.prefix(4), as: UTF8.self)
            let declared = Int(littleEndian32(header.suffix(4)))
            if identifier == "fmt " {
                if let body = try handle.read(upToCount: 16), body.count == 16 {
                    let channels = Int(littleEndian16(body[body.startIndex + 2..<body.startIndex + 4]))
                    let bits = Int(littleEndian16(body[body.startIndex + 14..<body.startIndex + 16]))
                    frameBytes = max(1, channels * bits / 8)
                }
            }
            if identifier == "data" {
                dataOffset = offset + 8
                declaredDataSize = declared
                break
            }
            // Les chunks sont alignés sur deux octets. Un chunk annonçant une taille absurde
            // (ce que fait justement un fichier non refermé) arrêterait le parcours ici.
            let advance = declared + (declared % 2)
            guard advance > 0, offset + 8 + advance <= size else { break }
            offset += 8 + advance
        }

        guard let dataOffset, frameBytes > 0 else {
            throw TranscriberError.invalidOperation(
                NSLocalizedString(
                    "recovery.unreadableHeader", bundle: .module,
                    value: "The header of this recording cannot be read.", comment: ""))
        }

        let actualDataSize = size - dataOffset
        let frames = actualDataSize / frameBytes
        guard frames > 0 else { return 0 }

        // Un en-tête déjà correct est laissé tel quel : la réparation ne doit jamais réécrire
        // un fichier valide, ne serait-ce que pour ne pas modifier sa date.
        // Le format RIFF annonce ses tailles sur 32 bits : au-delà de 4 Gio, aucune valeur
        // ne les exprime. Convertir sans borne piégerait, et le piège se produirait au
        // lancement, avant toute interaction, sur une capture de nuit laissée tourner.
        // On rend alors la durée mesurée sans réécrire un en-tête qu'on ne saurait pas
        // écrire juste.
        let fitsInHeader = size <= Int(UInt32.max)
        if declaredDataSize != actualDataSize, fitsInHeader {
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: littleEndianBytes(UInt32(size - 8)))
            try handle.seek(toOffset: UInt64(dataOffset - 4))
            try handle.write(contentsOf: littleEndianBytes(UInt32(actualDataSize)))
            try handle.synchronize()
        }

        return Double(frames) / sampleRate(of: url, fallback: 16000)
    }

    // MARK: - Utilitaires

    /// Fréquence annoncée par le chunk `fmt `, sans passer par AVFoundation : le fichier
    /// vient tout juste d'être réparé et peut encore être refusé par le décodeur.
    private static func sampleRate(of url: URL, fallback: Double) -> Double {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return fallback }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64), head.count >= 12 else { return fallback }
        let bytes = [UInt8](head)
        var offset = 12
        while offset + 8 <= bytes.count {
            let identifier = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let declared = Int(
                UInt32(bytes[offset + 4]) | UInt32(bytes[offset + 5]) << 8
                    | UInt32(bytes[offset + 6]) << 16 | UInt32(bytes[offset + 7]) << 24)
            if identifier == "fmt ", offset + 16 <= bytes.count {
                let rate =
                    UInt32(bytes[offset + 12]) | UInt32(bytes[offset + 13]) << 8
                    | UInt32(bytes[offset + 14]) << 16 | UInt32(bytes[offset + 15]) << 24
                return rate > 0 ? Double(rate) : fallback
            }
            let advance = declared + (declared % 2)
            guard advance > 0 else { break }
            offset += 8 + advance
        }
        return fallback
    }

    /// Vrai quand le processus qui a posé le marqueur peut encore écrire le fichier : réparer
    /// l'en-tête d'un fichier en cours d'écriture le corromprait.
    ///
    /// Un PID se recycle. Après une coupure de courant ou un plantage du système, celui d'une
    /// capture coupée revient souvent à un service lancé au démarrage, qui vit toute la
    /// session ; dans ce processus même, il peut être celui d'une instance précédente. Le
    /// marqueur passait alors pour une capture en cours, et l'enregistrement n'était jamais
    /// proposé. Un processus né après le début de la capture, ou une capture antérieure au
    /// démarrage du Mac, désignent donc un marqueur abandonné.
    static func mayStillBeWriting(_ marker: Marker) -> Bool {
        let pid = marker.processIdentifier
        if pid == ProcessInfo.processInfo.processIdentifier {
            return activeCaptures.contains(marker.audioPath)
        }
        guard isProcessAlive(pid) else { return false }
        return !isRecycled(
            captureStartedAt: marker.startedAt, processStartedAt: startDate(of: pid),
            bootedAt: bootDate())
    }

    /// Vrai quand le processus vivant qui porte le PID du marqueur ne peut pas être celui qui
    /// a commencé la capture.
    ///
    /// Les marges couvrent un réglage de l'horloge entre deux relevés. Prendre à tort une
    /// capture vivante pour une épave corromprait son fichier, l'erreur inverse ne fait que
    /// retarder la reprise : le doute laisse le marqueur en place.
    static func isRecycled(
        captureStartedAt: Date, processStartedAt: Date?, bootedAt: Date?
    ) -> Bool {
        // Une capture antérieure au démarrage du Mac est morte avec lui, quelle que soit sa
        // durée : ce cas couvre aussi une capture trop brève pour la règle suivante.
        if let bootedAt, captureStartedAt < bootedAt.addingTimeInterval(-10) { return true }
        // Le processus qui écrit une capture existait avant elle.
        if let processStartedAt, processStartedAt > captureStartedAt.addingTimeInterval(60) {
            return true
        }
        return false
    }

    /// `kill(pid, 0)` ne tue rien : il dit si le processus existe et si nous pouvons le
    /// signaler. `ESRCH` signifie qu'il a disparu, `EPERM` qu'il vit sous un autre compte.
    static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Naissance d'un processus. `sysctl` la donne pour tout processus, y compris ceux de
    /// root, quand `proc_pidinfo` refuse ces derniers (EPERM, relevé sur `launchd` et
    /// `coreaudiod`) : or ce sont eux qui reprennent les PID au démarrage.
    static func startDate(of pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0,
            size == MemoryLayout<kinfo_proc>.size
        else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(
            timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    private static func bootDate() -> Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else {
            return nil
        }
        return Date(
            timeIntervalSince1970: Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000)
    }

    private static func littleEndian32(_ slice: Data) -> UInt32 {
        let bytes = [UInt8](slice)
        guard bytes.count >= 4 else { return 0 }
        return UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
            | UInt32(bytes[3]) << 24
    }

    private static func littleEndian16(_ slice: Data) -> UInt16 {
        let bytes = [UInt8](slice)
        guard bytes.count >= 2 else { return 0 }
        return UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    }

    private static func littleEndianBytes(_ value: UInt32) -> [UInt8] {
        [
            UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    /// Ensemble partagé par toutes les sessions du processus. Swift 6 refuse une variable
    /// statique mutable : l'état vit dans une instance immuable qui le protège elle-même.
    private final class ActiveCaptures: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []

        func insert(_ path: String) {
            lock.withLock { _ = paths.insert(Self.key(path)) }
        }

        func remove(_ path: String) {
            lock.withLock { _ = paths.remove(Self.key(path)) }
        }

        func contains(_ path: String) -> Bool {
            lock.withLock { paths.contains(Self.key(path)) }
        }

        /// Le marqueur garde le chemin tel que la session l'a écrit ; la forme normalisée
        /// évite qu'un `..` ou une barre finale ne fasse manquer la correspondance.
        private static func key(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.path
        }
    }
}
