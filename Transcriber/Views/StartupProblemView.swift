import SwiftUI

/// Bibliothèque impossible à ouvrir au lancement : la cause, et ce qu'on peut y faire.
///
/// Le message brut s'affichait dans un bandeau rouge, l'application restait inerte et les
/// imports ne faisaient rien. Après un déplacement vers un disque externe débranché, seule
/// une commande `defaults` dans le Terminal ramenait l'emplacement par défaut.
struct StartupProblemView: View {

    let problem: StartupProblem
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Transcriber Cannot Open Your Library", systemImage: "externaldrive.badge.exclamationmark")
                .font(.title2.bold())
            Text(problem.message)
                .fixedSize(horizontal: false, vertical: true)
            if let suggestion = problem.suggestion {
                Text(suggestion)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let path = problem.path {
                Text(verbatim: path)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Text("Nothing has been deleted.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                if let path = problem.path {
                    Button("Show in Finder") { model.revealInFinder(path: path) }
                }
                Spacer()
                if !model.isUsingDefaultWorkspace {
                    Button("Use the Default Location") { model.useDefaultWorkspace() }
                }
                Button("Choose Another Location…") {
                    Task { await model.chooseWorkspaceLocation() }
                }
                if problem.canRetry {
                    Button("Try Again") { model.retryStart() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: 620)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 12)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }
}
