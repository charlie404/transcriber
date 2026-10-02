import AVFoundation
import Combine
import Foundation
import Observation
import TranscriberCore

/// Lecture audio synchronisée avec la transcription (EDI-02, EDI-03, EDI-04, EDI-06).
///
/// L'horloge est échantillonnée dix fois par seconde : le mot surligné suit la lecture à
/// moins de 100 ms près, la moitié des 200 ms exigés.
///
/// Ce n'est pas un réglage de confort. Chaque publication de `currentTime` salit le graphe
/// SwiftUI, et AppKit redemande alors sa taille minimale à la vue hôte, ce qui remet en page
/// tout l'arbre de la fenêtre : environ 33 ms par mise à jour, indépendamment de la longueur
/// de la transcription. À trente fois par seconde, la lecture consommait un cœur en continu.
/// La tête de lecture n'y perd rien de visible : sur une chronologie qui couvre tout
/// l'enregistrement, elle avance de moins d'un pixel en 100 ms.
@MainActor
@Observable
final class PlaybackController {

    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var loadedURL: URL?

    var rate: Float = 1.0 {
        didSet {
            player?.rate = isPlaying ? rate : 0
        }
    }

    /// L'observateur de temps doit être retiré explicitement : la vue appelle `unload()`
    /// quand elle disparaît (un `deinit` ne peut pas toucher un état isolé au fil principal).
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// La duree de l'element arrive de facon asynchrone. Un positionnement demande avant
    /// elle serait ramene a zero par la borne de `seek` : on le garde pour l'appliquer
    /// des que la duree est connue, sinon ouvrir un resultat de recherche laisse la tete
    /// de lecture a 00:00.
    private var deferredSeek: Double?


    /// Charge la source la plus fiable : le fichier d'origine s'il est lisible nativement,
    /// sinon la version normalisée 16 kHz déjà présente dans l'espace de travail.
    func load(recording: Recording) {
        let candidates: [URL] = {
            // Même règle que la confirmation de suppression de l'audio, qui annonce la fin de
            // la lecture quand seule la copie de travail est lisible.
            var list: [URL] = []
            if PlaybackSource.readsOriginal(recording),
                FileManager.default.fileExists(atPath: recording.sourcePath)
            {
                list.append(recording.sourceURL)
            }
            if let normalized = recording.normalizedAudioURL,
                FileManager.default.fileExists(atPath: normalized.path)
            {
                list.append(normalized)
            }
            return list
        }()

        guard let url = candidates.first else {
            unload()
            return
        }
        guard url != loadedURL else { return }
        load(url: url)
    }

    func load(url: URL) {
        unload()
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain  // vitesse variable sans déformer la voix
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        self.player = player
        self.loadedURL = url

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 10.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPlaying = false
            }
        }

        Task {
            let assetDuration = try? await item.asset.load(.duration)
            self.duration = assetDuration.map(CMTimeGetSeconds) ?? 0
            if let deferred = self.deferredSeek {
                self.deferredSeek = nil
                self.seek(to: deferred)
            }
        }
    }

    func unload() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player?.pause()
        player = nil
        loadedURL = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        deferredSeek = nil
    }

    // MARK: - Transport

    func play() {
        guard let player else { return }
        if currentTime >= duration - 0.05, duration > 0 { seek(to: 0) }
        player.rate = rate
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func seek(to time: Double) {
        guard let player else { return }
        guard duration > 0 else {
            deferredSeek = time
            currentTime = max(0, time)
            return
        }
        let clamped = min(max(0, time), max(0, duration))
        currentTime = clamped
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero)
        if isPlaying { player.rate = rate }
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    /// Vitesses proposées dans l'interface (EDI-06).
    static let availableRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    func cycleRate(forward: Bool) {
        let rates = Self.availableRates
        let index = rates.firstIndex(of: rate) ?? rates.firstIndex(of: 1.0)!
        let next = forward ? min(index + 1, rates.count - 1) : max(index - 1, 0)
        rate = rates[next]
    }
}
