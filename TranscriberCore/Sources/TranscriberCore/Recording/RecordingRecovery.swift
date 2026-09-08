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

    // MARK: - Marqueur

    public static func markerURL(forAudio audio: URL) -> URL {
        audio.deletingPathExtension().appendingPathExtension(markerExtension)
    }

    /// Pose le marqueur. Un échec d'écriture n'interrompt pas la capture : mieux vaut
    /// enregistrer sans filet que refuser d'enregistrer.
    public static func beginSession(_ marker: Marker) {
        guard let data = try? JSONEncoder().encode(marker) else { return }
        try? data.write(to: markerURL(forAudio: marker.audioURL), options: .atomic)
    }

    /// Retire le marqueur : la capture s'est terminée normalement.
    public static func endSession(audio: URL) {
        try? FileManager.default.removeItem(at: markerURL(forAudio: audio))
    }

    // MARK: - Balayage

    /// Enregistrements abandonnés trouvés dans l'espace de travail.
    ///
    /// Un marqueur dont le processus vit encore est ignoré : c'est une capture en cours,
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
            // Le processus tourne encore : la capture est en cours ailleurs.
            if isProcessAlive(marker.processIdentifier) { continue }

            let audio = marker.audioURL
            guard FileManager.default.fileExists(atPath: audio.path) else {
                try? FileManager.default.removeItem(at: markerURL)
                continue
            }
            guard let duration = try? repairWaveHeader(at: audio), duration > 0.5 else {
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

    /// `kill(pid, 0)` ne tue rien : il dit si le processus existe et si nous pouvons le
    /// signaler. `ESRCH` signifie qu'il a disparu, `EPERM` qu'il vit sous un autre compte.
    static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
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
}
