import AppKit
import SwiftUI
import TranscriberCore

/// Identifiant de la fenêtre d'accueil, partagé par la scène et par ce qui l'ouvre.
enum WelcomeWindow {
    static let id = "welcome"
}

/// Accueil du premier lancement.
///
/// Sur un Mac neuf, le premier fichier déposé déclenchait en silence un téléchargement d'un
/// demi-gigaoctet sous une barre figée à « Diarisation 45 % », puis une trentaine de secondes
/// de compilation des modèles : l'application passait pour bloquée. L'accueil dit ce que fait
/// l'application et ce qu'elle demande au Mac, obtient l'accord de télécharger avec la taille
/// réelle sous les yeux, montre l'avancement, puis paie la compilation avant le premier
/// fichier. Il ne revient plus une fois terminé ; le menu Aide le rouvre.
struct WelcomeView: View {

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .welcome

    private var setup: ModelSetup { .shared }

    enum Page {
        case welcome
        case models
        case preparing
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    switch page {
                    case .welcome: welcomePage
                    case .models: modelsPage
                    case .preparing: preparingPage
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
            }
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 620, height: 620)
        .task { await setup.refresh(model: model) }
    }

    // MARK: - Page 1 : ce que fait l'application, ce qu'elle demande au Mac

    private var welcomePage: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Welcome to Transcriber")
                        .font(.largeTitle.weight(.semibold))
                    Text("Transcription and speaker separation, on your Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                fact(
                    "waveform",
                    "Transcriber turns audio and video files, and what you record, into text, and tells the speakers apart."
                )
                fact(
                    "lock.shield",
                    "Everything runs on this Mac. Your recordings and transcripts stay on it, unless you turn on an external analysis service, which tells you where it sends them."
                )
                fact(
                    "arrow.down.circle",
                    "The network is used to download the models once, and for what you ask for. Settings ▸ Privacy lists every case."
                )
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    requirement(
                        met: isAppleSilicon, title: Text("A Mac with Apple silicon"), detail: nil)
                    requirement(
                        met: true, title: Text("macOS 14 or later"),
                        detail: Text("This Mac: macOS \(systemVersion)"))
                    requirement(
                        met: analysis.isAvailable,
                        title: Text(
                            "Summaries, meeting notes and questions with the macOS model: macOS 26 with Apple Intelligence turned on"
                        ),
                        detail: analysis.isAvailable
                            ? Text(analysis.explanation)
                            : Text(
                                "\(analysis.explanation) An external service you choose in Settings ▸ Analysis can do it instead."
                            ))
                    if let plan = setup.plan {
                        requirement(
                            met: nil,
                            title: Text(
                                "About \(ByteCountFormatter.string(fromByteCount: plan.totalBytes, countStyle: .file)) of disk space for the models"
                            ),
                            detail: nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Requirements").font(.headline)
            }
        }
    }

    private var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion)"
    }

    private var analysis: LocalIntelligence.Availability { LocalIntelligence.availability }

    private func fact(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `met` nul : une information, ni remplie ni manquée.
    private func requirement(met: Bool?, title: Text, detail: Text?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch met {
                case .some(true):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel(Text("Requirement met"))
                case .some(false):
                    Image(systemName: "minus.circle.fill").foregroundStyle(.orange)
                        .accessibilityLabel(Text("Not available on this Mac"))
                case .none:
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                title.fixedSize(horizontal: false, vertical: true)
                if let detail {
                    detail
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Page 2 : les modèles

    private var modelsPage: some View {
        @Bindable var settings = model.settings
        return VStack(alignment: .leading, spacing: 16) {
            Text("Download the Models")
                .font(.title2.weight(.semibold))
            Text(
                "Transcriber needs these models to transcribe and to tell speakers apart. They are downloaded once from Hugging Face, checked file by file, and kept in your workspace."
            )
            .fixedSize(horizontal: false, vertical: true)

            if let plan = setup.plan {
                VStack(spacing: 0) {
                    ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        ModelSetupRow(
                            item: item, progress: setup.progress?.report(for: item.id),
                            justInstalled: setup.progress?.isFinished(item.id) == true)
                    }
                }
                .padding(.horizontal, 12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

                if !plan.adoptable.isEmpty {
                    legacyBox(plan)
                }
            } else {
                ProgressView().controlSize(.small)
            }

            if let problem = setup.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Allow Model Downloads", isOn: $settings.allowModelDownloads)
                Text(
                    "When this is on, a model that is still missing is downloaded as soon as a transcription needs it, and the download shows in the queue. The same setting is in Settings ▸ Privacy."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Text("This window stays available in Help ▸ Welcome to Transcriber.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func legacyBox(_ plan: ModelSetupPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Models Already on This Mac", systemImage: "externaldrive.badge.checkmark")
                .font(.headline)
            Text(
                "\(plan.adoptable.count) model copies are in the folder used by earlier versions (~/Library/Application Support/FluidAudio/Models). Transcriber can check them and copy them into its workspace instead of downloading them again. The former folder is left as it is: other apps may use it."
            )
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Button("Check and Copy into the Workspace") { setup.adoptLegacyCopies(model: model) }
                .disabled(setup.isBusy)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Page 3 : préparation

    private var preparingPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Preparing the Models")
                .font(.title2.weight(.semibold))
            Text(
                "The first time the models are used, macOS compiles them for this Mac. This takes about half a minute, once after installing Transcriber and again after an update of Transcriber or macOS."
            )
            .fixedSize(horizontal: false, vertical: true)

            switch setup.preparation {
            case .notStarted, .running:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Preparing the models…")
                }
            case .ready:
                Label(
                    "Ready. Drop a file into the library, or record, to start.",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { setup.prepareEngines(model: model) }
                }
            }

            if setup.preparation != .ready {
                Text(
                    "You can start now: if the preparation is not finished, the first file waits for it."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { setup.prepareEngines(model: model) }
    }

    // MARK: - Boutons

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 12) {
            switch page {
            case .welcome:
                Spacer()
                Button("Continue") { page = .models }
                    .keyboardShortcut(.defaultAction)

            case .models:
                Button("Set Up Later") {
                    setup.markCompleted()
                    dismiss()
                }
                .help("Close this window. Help ▸ Welcome to Transcriber opens it again.")
                if let fraction = setup.overallFraction {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 160)
                        .accessibilityLabel(Text("Download progress"))
                }
                Spacer()
                if setup.isBusy {
                    Button("Cancel") { setup.cancel() }
                        .keyboardShortcut(.cancelAction)
                } else if let plan = setup.plan, !plan.isReady {
                    Button(
                        "Download (\(ByteCountFormatter.string(fromByteCount: plan.downloadBytes, countStyle: .file)))"
                    ) { setup.downloadMissing(model: model) }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") { page = .preparing }
                        .keyboardShortcut(.defaultAction)
                        .disabled(setup.plan == nil)
                }

            case .preparing:
                Spacer()
                Button("Start Using Transcriber") {
                    setup.markCompleted()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Une rangée par modèle requis : rôle, taille, état.
private struct ModelSetupRow: View {
    let item: ModelSetupPlan.Item
    let progress: ModelInstallProgress?
    /// Installé pendant l'opération en cours : le plan ne sera relu qu'à sa fin.
    let justInstalled: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.descriptor.name).fontWeight(.medium)
                Text(verbatim: "\(role) · \(size(item.descriptor.downloadSizeBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if item.location == .legacy {
                    Text("Used from the folder of earlier versions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if item.hasInterruptedDownload, !item.isInstalled, progress == nil {
                    Text("Interrupted download: it resumes where it stopped")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            status
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        // Une copie reprise de l'ancien dossier est installée pendant qu'on la vérifie : sa
        // vérification s'affiche jusqu'au bout.
        if justInstalled || (item.isInstalled && progress?.stage != .verifying) {
            Label("Installed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.callout)
        } else if let progress {
            VStack(alignment: .trailing, spacing: 2) {
                ProgressView(value: progress.fraction)
                    .frame(width: 120)
                Text(progressText(progress))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else {
            Text("To download")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func progressText(_ progress: ModelInstallProgress) -> String {
        switch progress.stage {
        case .downloading:
            return String(
                localized:
                    "\(size(progress.completedBytes)) of \(size(progress.totalBytes))")
        case .verifying:
            return String(localized: "Checking…")
        case .finishing:
            return String(localized: "Finishing…")
        }
    }

    private var role: String {
        switch item.descriptor.role {
        case .transcription: return String(localized: "Transcription")
        case .diarization: return String(localized: "Diarization")
        case .voiceActivity: return String(localized: "Speech detection")
        }
    }

    private var symbol: String {
        switch item.descriptor.role {
        case .transcription: return "text.bubble"
        case .diarization: return "person.2.wave.2"
        case .voiceActivity: return "waveform.badge.magnifyingglass"
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Ouvre l'accueil à l'ouverture de la fenêtre principale tant qu'il n'a pas été mené à son
/// terme.
///
/// Jamais par-dessus une capture ou un traitement : un appel en cours au lancement démarre une
/// capture, le dossier surveillé met des fichiers en file, et la reprise propose des travaux
/// interrompus. L'accueil prenait alors le premier plan et le clavier au milieu de l'action, à
/// quelqu'un qui n'est visiblement pas à son premier usage ; il revient à l'ouverture
/// suivante de la fenêtre, ou par Aide ▸ Bienvenue dans Transcriber.
///
/// Au lancement, la capture d'un appel et la file du dossier surveillé ne démarrent que
/// quelques secondes après l'apparition de la fenêtre : la décision attend donc qu'elles aient
/// pu se déclarer (`WelcomeLaunchDelay`), sans rien attendre quand aucune surveillance n'est
/// réglée.
private struct WelcomeAtFirstLaunch: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.task {
            guard !ModelSetup.shared.isCompleted else { return }
            let launched = NSRunningApplication.current.launchDate ?? Date()
            let wait = WelcomeLaunchDelay.remaining(
                sinceLaunch: Date().timeIntervalSince(launched),
                watchingFolder: !(model.settings.watchedFolderPath ?? "").isEmpty,
                watchingCalls: model.settings.automaticCallRecording)
            if wait > 0 {
                // Une fenêtre fermée pendant l'attente annule la tâche : rien ne s'ouvre.
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            guard !ModelSetup.shared.isCompleted, !model.isRecordingAnywhere,
                model.activeJobCount == 0, !model.presentResumePrompt,
                !model.presentRecordingRecovery
            else { return }
            openWindow(id: WelcomeWindow.id)
        }
    }
}

extension View {
    /// À poser sur la vue racine de la fenêtre principale.
    func welcomeAtFirstLaunch() -> some View {
        modifier(WelcomeAtFirstLaunch())
    }
}
