import Foundation

public enum TranscriberError: LocalizedError, Sendable {
    case unsupportedFile(URL)
    case noAudioTrack(URL)
    case audioDecodingFailed(String)
    case modelUnavailable(String)
    case engineFailure(String)
    case contentRefused
    case cancelled
    case notFound(String)
    case invalidOperation(String)
    case streamImportFailed(String)
    /// Le fichier n'est plus à l'emplacement enregistré.
    case fileMissing(URL)
    /// Le fichier existe mais ne se lit pas : abîmé, incomplet, ou d'un autre type que son
    /// extension. `detail` reprend l'explication du décodeur quand il en donne une.
    case unreadableMedia(URL, detail: String?)
    /// FFmpeg est nécessaire pour ce fichier et reste introuvable.
    case ffmpegMissing(URL)
    /// Le modèle demandé n'est pas installé, et aucun téléchargement n'a été autorisé.
    case modelNotInstalled(name: String, id: String)
    /// Identifiant de modèle que le catalogue ne connaît pas.
    case unknownModel(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFile(let url):
            return String(
                format: NSLocalizedString(
                    "error.unsupportedFile", bundle: .module,
                    value: "Unsupported format: %@", comment: ""),
                url.lastPathComponent)
        case .noAudioTrack(let url):
            return String(
                format: NSLocalizedString(
                    "error.noAudioTrack", bundle: .module,
                    value: "No audio track in %@", comment: ""),
                url.lastPathComponent)
        case .audioDecodingFailed(let detail):
            return String(
                format: NSLocalizedString(
                    "error.audioDecoding", bundle: .module,
                    value: "Cannot read audio: %@", comment: ""), detail)
        case .modelUnavailable(let name):
            return String(
                format: NSLocalizedString(
                    "error.modelUnavailable", bundle: .module,
                    value: "Model unavailable: %@", comment: ""), name)
        case .engineFailure(let detail):
            return String(
                format: NSLocalizedString(
                    "error.engineFailure", bundle: .module,
                    value: "Engine failure: %@", comment: ""), detail)
        case .contentRefused:
            // Le garde-fou du modèle du système, pas une panne : le distinguer évite de
            // chercher un défaut du côté de l'application, et de croire le fichier abîmé.
            return NSLocalizedString(
                "error.contentRefused", bundle: .module,
                value:
                    "The system language model declined to analyze this passage. It judges some subjects sensitive and refuses them; nothing is wrong with the recording.",
                comment: "")
        case .cancelled:
            return NSLocalizedString(
                "error.cancelled", bundle: .module, value: "Processing cancelled", comment: "")
        case .notFound(let what):
            return String(
                format: NSLocalizedString(
                    "error.notFound", bundle: .module, value: "Not found: %@", comment: ""), what)
        case .invalidOperation(let detail):
            return String(
                format: NSLocalizedString(
                    "error.invalidOperation", bundle: .module,
                    value: "Operation not possible: %@", comment: ""), detail)
        case .streamImportFailed(let detail):
            // Distinct de la lecture d'un fichier : rien n'a été décodé, la récupération
            // elle-même a échoué. Les confondre faisait annoncer « lecture audio impossible »
            // pour un téléchargement refusé, et cherchait le défaut du mauvais côté.
            return String(
                format: NSLocalizedString(
                    "error.streamImportFailed", bundle: .module,
                    value: "Import from the address failed: %@", comment: ""), detail)
        case .fileMissing(let url):
            // Un fichier déplacé s'annonçait comme un défaut de FFmpeg ou par « code 1 » :
            // l'utilisateur cherchait la panne du côté du décodeur alors que le fichier
            // avait seulement changé de place.
            return String(
                format: NSLocalizedString(
                    "error.fileMissing", bundle: .module,
                    value:
                        "File not found: “%@”. It was moved, renamed or deleted, or it is on a disk that is not connected.",
                    comment: "%@: file name."),
                url.lastPathComponent)
        case .unreadableMedia(let url, let detail):
            guard let detail, !detail.isEmpty else {
                return String(
                    format: NSLocalizedString(
                        "error.unreadableMedia", bundle: .module,
                        value:
                            "“%@” cannot be read: the file is damaged, incomplete, or not an audio or video file.",
                        comment: "%@: file name."),
                    url.lastPathComponent)
            }
            return String(
                format: NSLocalizedString(
                    "error.unreadableMediaDetail", bundle: .module,
                    value:
                        "“%1$@” cannot be read: the file is damaged, incomplete, or not an audio or video file (%2$@).",
                    comment:
                        "%1$@: file name. %2$@: technical reason given by the decoder, in English."),
                url.lastPathComponent, detail)
        case .ffmpegMissing(let url):
            return FFmpegTool.missingMessage(for: url)
        case .modelNotInstalled(let name, _):
            return String(
                format: NSLocalizedString(
                    "error.modelNotInstalled", bundle: .module,
                    value:
                        "The model “%@” is not installed. Download it in Settings ▸ Models, or turn on Settings ▸ Privacy ▸ Allow Model Downloads.",
                    comment: "%@: model name, such as Parakeet TDT 0.6B v3."),
                name)
        case .unknownModel(let identifier):
            return String(
                format: NSLocalizedString(
                    "error.unknownModel", bundle: .module,
                    value: "Unknown model: “%1$@”. Available models: %2$@.",
                    comment: "%1$@: identifier typed by the user. %2$@: list of valid identifiers."),
                identifier,
                ModelCatalog.descriptors.filter { $0.role == .transcription }.map(\.id)
                    .joined(separator: ", "))
        }
    }
}
