import Foundation

/// Attente de l'accueil au lancement, le temps que ce qui démarre seul se soit déclaré.
///
/// L'accueil ne s'ouvre pas par-dessus une capture ou un traitement. Décidé à l'apparition de
/// la fenêtre, il ne voyait ni l'appel déjà en cours, dont la capture démarre quelques
/// secondes plus tard, ni les fichiers du dossier surveillé, mis en file après le premier
/// parcours. Sans surveillance active, rien ne démarre seul et l'accueil n'attend pas : c'est
/// le cas d'une première installation.
public enum WelcomeLaunchDelay {
    /// Un fichier du dossier surveillé n'est confié à l'import qu'après trois relevés de
    /// taille identiques à une seconde d'intervalle (réglages par défaut de `FolderWatcher`),
    /// puis l'import le copie avant de le mettre en file.
    static let folderWatch: TimeInterval = 5

    /// Un appel déjà en cours ne démarre sa capture qu'après `startDelay` de micro occupé ;
    /// la marge couvre la mise en route de la capture.
    static var callWatch: TimeInterval { MicrophoneActivityMonitor.startDelay + 2 }

    /// Temps à attendre encore, `elapsed` secondes après le lancement. Une fenêtre rouverte
    /// plus tard n'attend rien.
    public static func remaining(
        sinceLaunch elapsed: TimeInterval, watchingFolder: Bool, watchingCalls: Bool
    ) -> TimeInterval {
        let settle = max(watchingFolder ? folderWatch : 0, watchingCalls ? callWatch : 0)
        return max(0, settle - elapsed)
    }
}
