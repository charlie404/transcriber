import AppIntents
import Foundation
import SwiftUI
import TranscriberCore

/// Actions Raccourcis (AUT-03) et service macOS (IMP-11).
///
/// Chaque action reste locale : elle passe par le même cœur que l'application et n'ouvre
/// aucune connexion.

@available(macOS 14.0, *)
struct TranscribeFileIntent: AppIntent {

    static let title: LocalizedStringResource = "Transcribe a File"
    static let description = IntentDescription(
        "Transcribes an audio or video file and identifies the speakers, entirely on your Mac.")
    static let openAppWhenRun = true

    @Parameter(title: "File")
    var file: IntentFile

    /// Rend le texte de la transcription, une fois le traitement terminé.
    ///
    /// L'action rendait le titre du fichier dès sa mise en file : enchaîner « Afficher le
    /// résultat » montrait un nom de fichier, et « Exporter une transcription » un document
    /// vide.
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let url = file.fileURL else {
            throw IntentError.message(String(localized: "The file could not be read."))
        }
        let text = try await IntentBridge.shared.transcribe(url: url)
        return .result(value: text)
    }
}

@available(macOS 14.0, *)
struct SearchTranscriptsIntent: AppIntent {

    static let title: LocalizedStringResource = "Search Transcripts"
    static let description = IntentDescription(
        "Searches for a word or phrase in all local transcripts.")

    @Parameter(title: "Search")
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let hits = try IntentBridge.shared.search(query)
        return .result(
            value: hits.prefix(20).map { hit in
                let time = TranscriptExporter.timecode(hit.start, includeMilliseconds: false)
                return
                    "\(hit.recordingTitle) · \(time) · \(hit.speakerName ?? String(localized: "Unknown Speaker")) : \(hit.snippet)"
            })
    }
}

@available(macOS 14.0, *)
struct ExportTranscriptIntent: AppIntent {

    static let title: LocalizedStringResource = "Export a Transcript"
    static let description = IntentDescription(
        "Returns the text of a transcript that has already been produced.")

    @Parameter(title: "Recording Title")
    var title: String

    @Parameter(title: "Format", default: .markdown)
    var format: ExportFormatAppEnum

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let text = try IntentBridge.shared.export(title: title, format: format.exportFormat)
        return .result(value: text)
    }
}

@available(macOS 14.0, *)
enum ExportFormatAppEnum: String, AppEnum {
    case text, markdown, json, srt, vtt

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Format")
    static let caseDisplayRepresentations: [ExportFormatAppEnum: DisplayRepresentation] = [
        .text: DisplayRepresentation(
            title: LocalizedStringResource(
                "exportFormat.text", defaultValue: "Text",
                comment: "Shortcuts export format: plain text (.txt), listed next to Markdown, JSON, SRT and WebVTT. It names a file format, not the Text settings tab.")),
        .markdown: "Markdown", .json: "JSON", .srt: "SRT", .vtt: "WebVTT",
    ]

    var exportFormat: ExportFormat {
        switch self {
        case .text: return .txt
        case .markdown: return .markdown
        case .json: return .json
        case .srt: return .srt
        case .vtt: return .vtt
        }
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case message(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .message(let text): return LocalizedStringResource(stringLiteral: text)
        }
    }
}

@available(macOS 14.0, *)
struct TranscriberShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranscribeFileIntent(),
            phrases: ["Transcribe with \(.applicationName)"],
            shortTitle: "Transcribe",
            systemImageName: "waveform")
        AppShortcut(
            intent: SearchTranscriptsIntent(),
            phrases: ["Search in \(.applicationName)"],
            shortTitle: "Search",
            systemImageName: "magnifyingglass")
    }
}

/// Point d'entrée partagé entre les actions Raccourcis et le service du Finder.
@MainActor
final class IntentBridge {

    static let shared = IntentBridge()

    /// Renseigné à la création de l'application, avant toute fenêtre.
    weak var model: AppModel? {
        didSet {
            guard model != nil, !pendingURLs.isEmpty else { return }
            let urls = pendingURLs
            pendingURLs = []
            open(urls)
        }
    }

    /// Fichiers reçus avant que le modèle ne soit relié.
    private var pendingURLs: [URL] = []

    /// Fenêtre principale, relevée par `MainWindowRoot`.
    weak var mainWindow: NSWindow?
    /// Rouvre la fenêtre principale quand elle a été fermée.
    var openMainWindow: (() -> Void)?

    /// Fichiers ouverts depuis le Finder ou déposés sur l'icône du Dock.
    func open(_ urls: [URL]) {
        guard let model else {
            pendingURLs += urls
            return
        }
        showMainWindow()
        model.importFiles(urls)
    }

    /// Ramène la fenêtre principale, ou la rouvre si elle a été fermée.
    ///
    /// Activer l'application ne recrée pas une fenêtre fermée : « Ouvrir Transcriber »
    /// cherchait une fenêtre existante, et ne montrait rien, ou une fenêtre de transcription
    /// à la place de la bibliothèque.
    func showMainWindow() {
        NSApp.activate()
        if let window = mainWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    /// Importe un fichier, le met en file et attend la fin de son traitement.
    ///
    /// L'issue est lue dans la file, pas dans le statut en base : celui-ci reste celui de la
    /// tentative précédente jusqu'au démarrage de la suivante, et un travail annulé avant son
    /// tour n'y écrit rien. Un doublon en échec rendait son ancienne erreur sans avoir été
    /// relancé, et un travail annulé faisait attendre l'action sans fin.
    func transcribe(url: URL) async throws -> String {
        guard let model, let store = model.store else {
            throw IntentError.message(String(localized: "The app is not ready."))
        }
        let recording = try importForTranscription(url: url)
        guard let id = recording.id else {
            throw IntentError.message(String(localized: "The file could not be read."))
        }
        // Un fichier déjà transcrit rend tout de suite son texte ; les autres partent en file,
        // la file gardant tel quel un travail déjà en cours ou en attente pour lui.
        switch recording.status {
        case .done: return try plainText(of: id, in: store)
        case .noSpeech: return ""
        case .pending, .processing, .failed, .cancelled: break
        }
        let requestedAt = Date()
        guard let queue = await model.enqueueForResult(recording) else {
            throw IntentError.message(
                model.isMovingWorkspace
                    ? AppModel.workspaceMoveInProgressMessage
                    : String(localized: "The app is not ready."))
        }
        switch try await QueuedTranscription.wait(
            for: id, requestedAt: requestedAt, in: queue, store: store)
        {
        case .done:
            return try plainText(of: id, in: store)
        case .noSpeech:
            return ""
        case .failed(let message):
            throw IntentError.message(message ?? String(localized: "Transcription failed"))
        case .cancelled, .inProgress:
            throw IntentError.message(String(localized: "The transcription was cancelled."))
        case .removed:
            throw IntentError.message(String(localized: "The recording was removed."))
        }
    }

    private func plainText(of recordingId: Int64, in store: LibraryStore) throws -> String {
        guard let document = try store.loadDocument(recordingId: recordingId) else { return "" }
        return String(decoding: try TranscriptExporter.render(document, format: .txt), as: UTF8.self)
    }

    /// Fait entrer le fichier en bibliothèque, ou retrouve l'exemplaire qui y est déjà, sans
    /// le mettre en file : c'est l'appelant qui décide s'il faut le traiter.
    private func importForTranscription(url: URL) throws -> Recording {
        guard let model, let store = model.store else {
            throw IntentError.message(String(localized: "The app is not ready."))
        }
        // Un enregistrement inséré pendant un déplacement de l'espace viserait l'ancienne
        // base, déjà sauvegardée.
        guard !model.isMovingWorkspace else {
            throw IntentError.message(AppModel.workspaceMoveInProgressMessage)
        }
        guard MediaFormats.isSupported(url) else {
            throw IntentError.message(
                String(localized: "Unsupported format: \(url.lastPathComponent)"))
        }
        // L'empreinte du fichier était sautée sur ce chemin : une action Raccourcis ou le
        // service du Finder créaient un second exemplaire d'un fichier déjà transcrit, que
        // rien ensuite ne rapprochait de l'original. La détection vit dans MediaImporter.
        var recording = Recording(
            sourcePath: url.path,
            checksum: try? AudioNormalizer.quickChecksum(of: url),
            title: url.deletingPathExtension().lastPathComponent,
            mediaKind: MediaFormats.kind(for: url) ?? .audio,
            fileFormat: url.pathExtension.lowercased())
        if let checksum = recording.checksum,
            let existing = try store.recordingByChecksum(checksum)
        {
            model.selection = existing.id
            return existing
        }
        recording = try store.insert(recording)
        model.selection = recording.id
        return recording
    }

    func search(_ query: String) throws -> [SearchHit] {
        guard let store = model?.store else {
            throw IntentError.message(String(localized: "The app is not ready."))
        }
        return try store.search(query)
    }

    func export(title: String, format: ExportFormat) throws -> String {
        guard let store = model?.store else {
            throw IntentError.message(String(localized: "The app is not ready."))
        }
        let recordings = try store.allRecordings()
        // Un titre exact l'emporte sur un titre qui le contient : « Bilan » ne doit pas
        // rendre « Bilan d'étape » importé plus tard.
        let exact = recordings.first {
            $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        guard
            let recording = exact
                ?? recordings.first(where: { $0.title.localizedCaseInsensitiveContains(title) }),
            let id = recording.id, let document = try store.loadDocument(recordingId: id)
        else {
            throw IntentError.message(String(localized: "No transcript matches “\(title)”."))
        }
        // Un fichier encore en file rendait un document réduit à son titre, sans erreur. Seuls
        // l'attente et le traitement en cours sont « pas encore terminés » : un fichier sans
        // parole, en échec ou annulé a fini, et le message le dit.
        switch recording.status {
        case .done:
            break
        case .pending, .processing:
            throw IntentError.message(
                String(localized: "The transcript of “\(recording.title)” is not finished yet."))
        case .noSpeech:
            throw IntentError.message(
                String(localized: "No speech was found in “\(recording.title)”."))
        case .failed:
            throw IntentError.message(
                String(localized: "The transcription of “\(recording.title)” failed."))
        case .cancelled:
            throw IntentError.message(
                String(localized: "The transcription of “\(recording.title)” was cancelled."))
        }
        return String(
            decoding: try TranscriptExporter.render(document, format: format), as: UTF8.self)
    }
}

/// IMP-10 et IMP-11 · Service macOS : « Transcrire avec Transcriber » apparaît dans le menu
/// contextuel du Finder et dans le menu Services de toutes les applications.
final class TranscriberService: NSObject {

    @objc
    func transcribeFiles(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        let urls =
            (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        let supported = MediaImporter.expand(urls)
        guard !supported.isEmpty else {
            error.pointee = String(localized: "No supported audio or video file.") as NSString
            return
        }
        Task { @MainActor in IntentBridge.shared.open(supported) }
    }
}
