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
        }
    }
}
