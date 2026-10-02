import Foundation
@preconcurrency import UserNotifications

/// Notifications de l'application : fins de traitement, enregistrement automatique des
/// appels, dossier surveillé.
///
/// Une notification ne bloque rien : elle remplace les alertes modales qui revenaient à
/// chaque lancement, et elle atteint l'utilisateur quand aucune fenêtre n'est ouverte, en
/// mode barre des menus.
@MainActor
enum AppNotifications {

    /// Catégorie d'un appel enregistré automatiquement : bouton « Arrêter ».
    static let callCategory = "callRecording"
    /// Catégorie d'une surveillance de dossier arrêtée : choisir un autre dossier, ou
    /// arrêter la surveillance.
    static let folderCategory = "folderWatch"

    static let stopRecordingAction = "stopRecording"
    static let chooseFolderAction = "chooseFolder"
    static let stopWatchingAction = "stopWatching"

    static func registerCategories() {
        let stop = UNNotificationAction(
            identifier: stopRecordingAction, title: String(localized: "Stop Recording"),
            options: [.destructive])
        let choose = UNNotificationAction(
            identifier: chooseFolderAction, title: String(localized: "Choose Another Folder…"),
            options: [.foreground])
        let stopWatching = UNNotificationAction(
            identifier: stopWatchingAction, title: String(localized: "Stop Watching"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: callCategory, actions: [stop], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: folderCategory, actions: [choose, stopWatching],
                intentIdentifiers: [], options: []),
        ])
    }

    /// Demande l'autorisation au moment où elle sert, et jamais plus d'une fois.
    static func requestAuthorization() {
        Task {
            _ = try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
        }
    }

    static func post(
        title: String, body: String, category: String? = nil, recordingId: Int64? = nil
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        if let recordingId { content.userInfo = ["recordingId": recordingId] }
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional:
                try? await center.add(request)
            case .notDetermined:
                // Sans cette demande, l'autorisation restait indéterminée et rien n'était
                // jamais notifié, case cochée.
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true
                else { return }
                try? await center.add(request)
            default:
                return
            }
        }
    }
}
