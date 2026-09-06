import Foundation

public enum TranscriberError: LocalizedError, Sendable {
    case unsupportedFile(URL)
    case noAudioTrack(URL)
    case audioDecodingFailed(String)
    case modelUnavailable(String)
    case engineFailure(String)
    case cancelled
    case notFound(String)
    case invalidOperation(String)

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
        }
    }
}
