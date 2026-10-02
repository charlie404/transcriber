import AppKit
import Foundation
import TranscriberCore

/// Captures lancées depuis la barre des menus et enregistrement automatique des appels
/// (REC-06, REC-08).
extension AppModel {

    /// Vrai dès qu'une capture tourne ou se prépare, quelle que soit la surface qui l'a
    /// lancée.
    ///
    /// L'état de préparation compte : pendant qu'une capture micro et système attendait
    /// ScreenCaptureKit, le moniteur d'appel voyait le micro s'allumer et lançait une seconde
    /// capture, qui écrasait la première.
    var isRecordingAnywhere: Bool {
        if case .preparing = recorder.state { return true }
        return recorder.isRecording || isMenuBarRecording || isMenuBarStarting
    }

    /// Referme proprement la capture en cours avant que l'application ne quitte.
    ///
    /// Sans cela, ⌘Q pendant un entretien laissait le fichier ouvert : l'audio restait sur
    /// le disque, mais son en-tête annonçait une longueur nulle et rien en base ne signalait
    /// son existence. La reprise au lancement suivant le retrouve désormais, mais un arrêt
    /// propre vaut mieux qu'une réparation : il verse l'enregistrement en bibliothèque avec
    /// sa durée exacte.
    func finishRecordingBeforeQuitting() async {
        if isMenuBarRecording { await stopMenuBarRecording() }
        if recorder.isRecording, let result = await recorder.stop() { importRecording(result) }
    }

    // MARK: - Barre des menus

    /// - Parameter startedByCall: capture lancée par le moniteur d'appel. Elle seule s'arrête
    ///   à la fin de l'appel ; une capture lancée à la main appartient à l'utilisateur.
    func startMenuBarRecording(sources requested: CaptureSources, startedByCall: Bool = false)
        async
    {
        // Deux sessions concurrentes sur le même micro produisaient deux fichiers rivaux :
        // la barre des menus et le volet « Enregistrer » partagent le même verrou.
        guard !isRecordingAnywhere else { return }
        // Une capture écrite dans l'ancien espace pendant son déplacement disparaîtrait avec
        // lui.
        guard !isMovingWorkspace else {
            let reason = Self.workspaceMoveInProgressMessage
            menuBarError = reason
            if startedByCall {
                AppNotifications.post(
                    title: String(localized: "The call could not be recorded"), body: reason)
            }
            return
        }
        isMenuBarStarting = true
        menuBarStartedByCall = startedByCall
        menuBarStopRequested = false
        menuBarError = nil
        menuBarFallbackNote = nil
        defer { isMenuBarStarting = false }

        var sources = requested
        if startedByCall {
            sources = CallRecordingPolicy.sources(screenRecording: CapturePermissions.screenRecording)
            if !sources.systemAudio {
                menuBarFallbackNote = String(
                    localized:
                        "Screen Recording is not allowed for Transcriber, so only your microphone is recorded during this call.")
            }
        }

        var session = makeMenuBarSession(sources: sources)
        do {
            try await session.start()
        } catch where startedByCall && sources.systemAudio {
            // Le son du système refusé ou indisponible : le micro seul vaut mieux qu'un appel
            // perdu en entier, voix de l'utilisateur comprise.
            menuBarFallbackNote = String(
                localized:
                    "The sound of the call could not be captured (\(error.localizedDescription)). Only your microphone is recorded.")
            sources = .microphoneOnly
            session = makeMenuBarSession(sources: sources)
            do {
                try await session.start()
            } catch {
                menuBarStartFailed(error, startedByCall: startedByCall)
                return
            }
        } catch {
            menuBarStartFailed(error, startedByCall: startedByCall)
            return
        }

        menuBarSession = session
        isMenuBarRecording = true
        menuBarWarning = nil
        watchMenuBarCapture(session, sources: sources)
        let started = Date()
        menuBarTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.menuBarElapsed = Date().timeIntervalSince(started)
            }
        }
        if startedByCall {
            AppNotifications.post(
                title: String(localized: "Recording a call"),
                body: menuBarFallbackNote
                    ?? String(
                        localized:
                            "Transcriber is recording your microphone and the sound of the call. Make sure the other participants agree to being recorded."),
                category: AppNotifications.callCategory)
        }
        // L'appel a pu finir pendant le démarrage.
        if menuBarStopRequested { await stopMenuBarRecording() }
    }

    private func makeMenuBarSession(sources: CaptureSources) -> RecordingSession {
        // Nom horodaté à la seconde et suffixé en cas de collision : deux captures lancées
        // dans la même minute recevaient le même nom, et la seconde effaçait la première.
        let destination = RecordingFileNaming.newRecordingURL(
            in: workspace.recordingsDirectory, title: { String(localized: "Recording \($0)") })
        // Le micro choisi dans l'écran Enregistrer vaut aussi pour la barre des menus, qui
        // ouvrait toujours l'entrée par défaut.
        return RecordingSession(
            destination: destination, sources: sources,
            deviceID: sources.microphone ? recorder.selectedDeviceID : nil)
    }

    private func menuBarStartFailed(_ error: Error, startedByCall: Bool) {
        menuBarStartedByCall = false
        releaseCallMonitorIfUnneeded()
        menuBarError = error.localizedDescription
        if startedByCall {
            AppNotifications.post(
                title: String(localized: "The call could not be recorded"),
                body: error.localizedDescription)
        }
    }

    /// - Parameter transcribe: vrai pour « Arrêter et transcrire », qui transcrit quel que
    ///   soit le réglage d'import ; nil pour suivre ce réglage.
    func stopMenuBarRecording(transcribe: Bool? = nil) async {
        guard let session = menuBarSession else { return }
        let wasCall = menuBarStartedByCall
        menuBarTimer?.cancel()
        menuBarWatch?.cancel()
        isMenuBarRecording = false
        menuBarStartedByCall = false
        releaseCallMonitorIfUnneeded()
        menuBarElapsed = 0
        menuBarSession = nil
        do {
            let result = try await session.stop()
            importRecording(result, transcribe: transcribe)
            if wasCall {
                AppNotifications.post(
                    title: String(localized: "Call recording stopped"),
                    body: result.url.deletingPathExtension().lastPathComponent,
                    recordingId: selection)
            }
        } catch {
            // Une écriture qui a échoué en cours de route rend le fichier tronqué : sans ce
            // message, la barre des menus se contentait de ne rien importer.
            menuBarError = error.localizedDescription
            if wasCall {
                AppNotifications.post(
                    title: String(localized: "Recording failed"), body: error.localizedDescription)
            }
        }
        menuBarWarning = nil
        menuBarFallbackNote = nil
    }

    /// Une capture sans fenêtre n'a aucun vumètre pour trahir un micro muet ou un flux mort.
    /// Le guet est celui du cœur, le même que celui de la fenêtre : celui de la barre des
    /// menus ne voyait ni un son du système tari ni un micro qui ne livre que des zéros.
    private func watchMenuBarCapture(_ session: RecordingSession, sources: CaptureSources) {
        menuBarWatch?.cancel()
        menuBarWatch = Task { [weak self] in
            var watch = CaptureWatch(sources: sources)
            var notified: Set<CaptureAlert> = []
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let report = await session.captureDiagnostics
                guard let self, self.isMenuBarRecording else { return }
                let alerts = watch.review(report)
                self.menuBarWarning =
                    alerts.isEmpty ? nil : alerts.map(\.message).joined(separator: " · ")
                // Une capture lancée par un appel n'a personne devant le menu : une anomalie
                // nouvelle s'annonce une fois.
                if self.menuBarStartedByCall {
                    for alert in alerts where notified.insert(alert).inserted {
                        AppNotifications.post(
                            title: String(localized: "Call recording problem"),
                            body: alert.message, category: AppNotifications.callCategory)
                    }
                }
            }
        }
    }

    // MARK: - Enregistrement automatique des appels

    /// Active ou coupe « Démarrer au début d'un appel », sur un geste de l'utilisateur.
    ///
    /// La première activation explique ce qui sera enregistré et rappelle que les autres
    /// participants doivent en être informés ; rien ne le disait, alors que la loi de
    /// nombreux pays l'exige pour des paroles privées.
    func requestAutomaticCallRecording(_ enabled: Bool) {
        if enabled, !settings.callRecordingConsentGiven {
            guard confirmAutomaticCallRecording() else { return }
            settings.callRecordingConsentGiven = true
        }
        settings.automaticCallRecording = enabled
        if enabled {
            if microphoneMonitor == nil { armCallMonitor(true) }
            AppNotifications.requestAuthorization()
        } else {
            // Une capture lancée par un appel en cours garde le moniteur qui l'arrêtera à la
            // fin de cet appel, comme le menu l'annonce ; l'option coupée n'en démarre plus.
            releaseCallMonitorIfUnneeded()
        }
    }

    /// Débranche le moniteur d'appel quand plus rien ne l'attend : option coupée, et aucune
    /// capture lancée par un appel à arrêter.
    func releaseCallMonitorIfUnneeded() {
        guard microphoneMonitor != nil,
            !CallRecordingPolicy.keepsMonitoring(
                isEnabled: settings.automaticCallRecording,
                captureStartedByCall: menuBarStartedByCall)
        else { return }
        armCallMonitor(false)
    }

    /// Branche le moniteur sans toucher au réglage : au lancement, le réglage est lu, pas
    /// réécrit.
    func armCallMonitor(_ enabled: Bool) {
        microphoneMonitor?.stop()
        microphoneMonitor = nil
        guard enabled, MicrophoneActivityMonitor.availability == .available else { return }
        let monitor = MicrophoneActivityMonitor { [weak self] inUse in
            Task { @MainActor in await self?.callActivityChanged(inUse) }
        }
        monitor.start()
        microphoneMonitor = monitor
    }

    private func callActivityChanged(_ active: Bool) async {
        switch CallRecordingPolicy.decision(
            callActive: active, isRecordingAnywhere: isRecordingAnywhere,
            captureStartedByCall: menuBarStartedByCall,
            isEnabled: settings.automaticCallRecording)
        {
        case .start:
            await startMenuBarRecording(sources: .both, startedByCall: true)
        case .stop:
            if isMenuBarStarting {
                menuBarStopRequested = true
            } else {
                await stopMenuBarRecording()
            }
        case .ignore:
            break
        }
    }

    private func confirmAutomaticCallRecording() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Record Calls Automatically?")
        alert.informativeText = String(
            localized:
                "Transcriber starts recording once another app has been using the microphone for a few seconds, which usually means a call has begun, and stops about ten seconds after the call ends. Your microphone and the sound of the call are recorded on this Mac.\n\nIn many countries, recording a conversation requires the consent of the people taking part. Tell them before the call is recorded.")
        alert.addButton(withTitle: String(localized: "Turn On"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Ce qui empêche l'enregistrement automatique d'un appel d'être complet, dit avant
    /// l'appel plutôt qu'après.
    var callRecordingLimitation: String? {
        if MicrophoneActivityMonitor.availability != .available {
            return MicrophoneActivityMonitor.unavailableMessage
        }
        if CapturePermissions.microphone == .denied {
            return CapturePermissions.microphoneRefusalMessage()
        }
        if CapturePermissions.screenRecording != .granted {
            return String(
                localized:
                    "Screen Recording is not allowed for Transcriber: only your microphone will be recorded during calls.")
        }
        return nil
    }

    // MARK: - Fermeture

    /// Confirme la fermeture quand des fichiers sont en cours de traitement ou en attente.
    ///
    /// ⌘Q au milieu d'un lot quittait sans un mot. La file est inscrite en base et sera
    /// proposée au lancement suivant : le dire rassure, et laisse le choix d'attendre.
    func confirmQuitDuringProcessing() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit While Transcribing?")
        alert.informativeText = String(
            localized:
                "Files still being processed or waiting: \(activeJobCount). They will be offered for resumption at the next launch, and the work already done is kept.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Ce que la relance pour la langue de l'interface va interrompre, dit avant de relancer.
    ///
    /// La relance sort par `exit` : la confirmation de fermeture pendant un traitement ne
    /// s'affiche pas, et les transcriptions en cours ou en attente s'arrêtaient sans que
    /// l'alerte le dise. Un enregistrement refermé avant la relance part lui aussi en file
    /// quand l'import lance la transcription.
    var relaunchWarning: String {
        var sentences = [String(localized: "The language change takes effect after restarting.")]
        if isRecordingAnywhere {
            sentences.append(
                String(localized: "The recording in progress is stopped and added to the library first."))
        }
        if activeJobCount > 0 || (isRecordingAnywhere && settings.autoStartProcessing) {
            sentences.append(
                String(
                    localized:
                        "Transcriptions in progress or waiting are interrupted, and offered for resumption at the next launch."))
        }
        return sentences.joined(separator: " ")
    }

    /// Relance l'application pour appliquer la langue de l'interface, après avoir refermé
    /// proprement une capture en cours.
    ///
    /// La relance sortait par `exit`, qui contourne la fermeture normale : une capture en
    /// cours s'arrêtait net, fichier ouvert, et ne revenait qu'à un lancement ultérieur,
    /// amputée de ses dernières secondes.
    func relaunchForLanguageChange() async {
        await finishRecordingBeforeQuitting()
        AppLanguage.relaunch()
    }
}
