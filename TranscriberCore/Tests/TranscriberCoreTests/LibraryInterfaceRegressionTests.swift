import CoreAudio
import Foundation
import GRDB
import XCTest

@testable import TranscriberCore

/// Non-régression des règles que la bibliothèque, la recherche et l'écran Enregistrer
/// appliquent avant d'afficher ou d'agir : ce qu'une ligne de progression montre, ce qu'une
/// confirmation annonce, ce qu'un écran vide dit. Une vue SwiftUI ne se teste pas ; ces choix,
/// placés ici, si.
final class LibraryInterfaceRegressionTests: XCTestCase {

    // MARK: - Progression

    /// Pendant le téléchargement des modèles, `overall` reste à zéro et l'étape à
    /// « Préparation » : la barre doit suivre le téléchargement, et le libellé le nommer.
    func testDownloadingModelsShowsTheDownloadAndItsProgress() {
        let progress = PipelineProgress(
            step: .preparing, stepFraction: 0, estimatedRemaining: 600,
            activity: .downloadingModels, activityFraction: 0.42)

        let shown = ProgressPresentation(progress)

        XCTAssertEqual(shown.caption, .activity(try XCTUnwrap(progress.activityLabel)))
        XCTAssertEqual(shown.fraction, 0.42)
        XCTAssertNil(shown.percent, "le libellé porte déjà le pourcentage du téléchargement")
        XCTAssertNil(shown.remaining, "l'estimation porte sur le traitement, pas sur le téléchargement")
    }

    /// Une barre immobile pendant le regroupement des voix fait croire à un blocage.
    func testUnmeasurableActivityShowsAnIndeterminateBar() {
        let progress = PipelineProgress(
            step: .diarizing, stepFraction: 0.5, activity: .groupingVoices)

        let shown = ProgressPresentation(progress)

        XCTAssertEqual(shown.caption, .activity(PipelineProgress.Activity.groupingVoices.label))
        XCTAssertNil(shown.fraction)
        XCTAssertNil(shown.percent)
    }

    func testStepWithoutActivityShowsTheOverallProgress() {
        let progress = PipelineProgress(step: .transcribing, stepFraction: 0.5, estimatedRemaining: 125)

        let shown = ProgressPresentation(progress)

        XCTAssertEqual(shown.caption, .step(.transcribing))
        XCTAssertEqual(try XCTUnwrap(shown.fraction), progress.overall, accuracy: 0.0001)
        XCTAssertEqual(shown.percent, Int(progress.overall * 100))
        XCTAssertEqual(shown.remaining, .minutes(2))
    }

    /// La file affichait « il reste environ 0 min » pendant la dernière minute.
    func testRemainingTimeNeverShowsZeroMinutes() {
        XCTAssertEqual(ProgressPresentation.remaining(42), .seconds(42))
        XCTAssertEqual(ProgressPresentation.remaining(59.9), .seconds(59))
        XCTAssertEqual(ProgressPresentation.remaining(61), .minutes(1))
        XCTAssertEqual(ProgressPresentation.remaining(150), .minutes(3))
        XCTAssertNil(ProgressPresentation.remaining(0.4))
        XCTAssertNil(ProgressPresentation.remaining(.infinity))
    }

    /// Une ligne en échec faute de modèle propose d'ouvrir les réglages ; les autres échecs,
    /// non.
    func testRecognizesAFailureCausedByAMissingModel() throws {
        let descriptor = try XCTUnwrap(ModelCatalog.descriptors.first)
        let message = TranscriberError.modelNotInstalled(name: descriptor.name, id: descriptor.id)
            .localizedDescription

        XCTAssertTrue(ModelCatalog.isMissingModelFailure(message))
        XCTAssertFalse(ModelCatalog.isMissingModelFailure("The file could not be decoded."))
        XCTAssertFalse(ModelCatalog.isMissingModelFailure(nil))
    }

    // MARK: - Micro choisi

    private func device(_ id: AudioDeviceID, uid: String, isDefault: Bool = false)
        -> AudioInputDevice
    {
        AudioInputDevice(id: id, uid: uid, name: uid, channelCount: 1, isDefault: isDefault)
    }

    /// Un micro débranché restait sélectionné et faisait échouer l'enregistrement suivant.
    func testForgetsAMicrophoneThatIsNoLongerConnected() {
        let devices = [device(52, uid: "BuiltIn", isDefault: true)]

        let resolution = InputDeviceChoice.resolve(selectedUID: "USB-Mic", among: devices)

        XCTAssertNil(resolution.deviceID, "l'entrée par défaut du système prend le relais")
        XCTAssertNil(resolution.uid)
        XCTAssertTrue(resolution.lostDevice)
    }

    /// L'identifiant CoreAudio d'un périphérique change d'un branchement à l'autre, son UID non.
    func testFindsAReconnectedMicrophoneByItsUID() {
        let devices = [device(52, uid: "BuiltIn", isDefault: true), device(118, uid: "USB-Mic")]

        let resolution = InputDeviceChoice.resolve(selectedUID: "USB-Mic", among: devices)

        XCTAssertEqual(resolution.deviceID, 118)
        XCTAssertEqual(resolution.uid, "USB-Mic")
        XCTAssertFalse(resolution.lostDevice)
    }

    func testWithoutAChoiceTheDefaultInputIsFollowed() {
        let resolution = InputDeviceChoice.resolve(
            selectedUID: nil, among: [device(52, uid: "BuiltIn", isDefault: true)])

        XCTAssertNil(resolution.deviceID)
        XCTAssertFalse(resolution.lostDevice)
    }

    // MARK: - Texte en direct

    func testLiveTextShowsOnlyTheEndOfALongSession() {
        let text = (1...2000).map { "mot\($0)" }.joined(separator: " ")

        let window = LiveTextWindow.tail(of: text, limit: 100)

        XCTAssertTrue(window.isTruncated)
        XCTAssertLessThanOrEqual(window.text.count, 100)
        XCTAssertTrue(window.text.hasSuffix("mot2000"))
        let words = Set(text.split(separator: " "))
        let first = window.text.split(separator: " ").first ?? ""
        XCTAssertTrue(words.contains(first), "le premier mot affiché est entier, pas un morceau coupé")
    }

    func testShortLiveTextIsShownWhole() {
        let window = LiveTextWindow.tail(of: "Bonjour à tous", limit: 100)

        XCTAssertEqual(window.text, "Bonjour à tous")
        XCTAssertFalse(window.isTruncated)
    }

    // MARK: - Provenance de l'audio

    /// La confirmation de « Supprimer l'audio » et celle de la suppression définitive disent
    /// ce qui arrive à l'original : il ne reste qu'une capture faite avec l'application.
    func testCapturesAreToldApartFromImportedFiles() {
        let workspace = Workspace(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("a2-ownership-\(UUID().uuidString)", isDirectory: true))
        let capture = Recording(
            id: 1, sourcePath: workspace.recordingsDirectory.appendingPathComponent("Réunion.wav").path,
            title: "Réunion")
        let imported = Recording(id: 2, sourcePath: "/Users/someone/Desktop/entretien.m4a", title: "Entretien")
        let neighbour = Recording(
            id: 3,
            sourcePath: workspace.root.appendingPathComponent("Recordings-old/vieux.wav").path,
            title: "Vieux")

        let ownership = AudioOwnership.classify([capture, imported, neighbour], in: workspace)

        XCTAssertEqual(ownership.captured, [1])
        XCTAssertEqual(ownership.imported, [2, 3])
    }

    // MARK: - Retranscription

    func testRetranscriptionImpactCountsTheCorrectionsOfEachRecording() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let corrected = try XCTUnwrap(
            store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A", status: .done)).id)
        let untouched = try XCTUnwrap(
            store.insert(Recording(sourcePath: "/tmp/b.wav", title: "B", status: .done)).id)
        try store.database.write { db in
            for kind in [ManualEdit.Kind.text, .text, .speakerName] {
                var edit = ManualEdit(recordingId: corrected, kind: kind)
                try edit.insert(db)
            }
        }

        let impact = try store.retranscriptionImpact(of: [untouched, corrected])

        XCTAssertEqual(impact.correctedRecordings, [corrected])
        XCTAssertEqual(impact.counts, [.text: 2, .speakerName: 1])
        XCTAssertEqual(impact.total, 3)
        XCTAssertTrue(impact.hasCorrections)
        XCTAssertFalse(try store.retranscriptionImpact(of: [untouched]).hasCorrections)
    }

    /// La règle de la confirmation : une retranscription qui ne remplace aucune correction
    /// part sans question ; une base muette compte comme des corrections possibles.
    func testRetranscriptionIsConfirmedOnlyWhenCorrectionsMayBeLost() {
        let untouched: RetranscriptionImpact? = RetranscriptionImpact(
            correctedRecordings: [], counts: [:])
        let corrected: RetranscriptionImpact? = RetranscriptionImpact(
            correctedRecordings: [7], counts: [.speakerName: 1])
        let unknown: RetranscriptionImpact? = nil

        XCTAssertFalse(untouched.needsConfirmation)
        XCTAssertTrue(corrected.needsConfirmation)
        XCTAssertTrue(unknown.needsConfirmation, "une base muette ne prouve pas l'absence de corrections")
    }

    /// Une retranscription qui échoue laisse en place le document corrigé, avec le statut
    /// « échec » : « Transcrire » le range parmi les fichiers non terminés, et le remplacerait
    /// sans demander si la règle ne regardait que les fichiers terminés.
    func testTranscribingAFailedRecordingWeighsItsCorrections() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let failed = try XCTUnwrap(
            store.insert(Recording(sourcePath: "/tmp/f.wav", title: "F", status: .failed)).id)
        let fresh = try XCTUnwrap(
            store.insert(Recording(sourcePath: "/tmp/p.wav", title: "P", status: .pending)).id)
        try store.database.write { db in
            var edit = ManualEdit(recordingId: failed, kind: .text)
            try edit.insert(db)
        }
        let batch = RecordingSelection.transcriptionBatch(
            for: [failed, fresh], in: try store.allRecordings())

        let impact: RetranscriptionImpact? = try store.retranscriptionImpact(of: batch.toTranscribe)

        XCTAssertEqual(batch.toTranscribe, [failed, fresh])
        XCTAssertEqual(impact?.correctedRecordings, [failed])
        XCTAssertTrue(impact.needsConfirmation)
        let freshOnly: RetranscriptionImpact? = try store.retranscriptionImpact(of: [fresh])
        XCTAssertFalse(freshOnly.needsConfirmation, "un fichier jamais transcrit part sans question")
    }

    // MARK: - Étiquettes

    /// Supprimer une étiquette la retirait de tous ses fichiers sans retour : la reposer
    /// demandait de retrouver chacun d'eux.
    func testDeletingATagCanBeUndoneWithTheRecordingsThatCarriedIt() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let a = try XCTUnwrap(store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A")).id)
        let b = try XCTUnwrap(store.insert(Recording(sourcePath: "/tmp/b.wav", title: "B")).id)
        let c = try XCTUnwrap(store.insert(Recording(sourcePath: "/tmp/c.wav", title: "C")).id)
        let tag = try store.createTag(name: "Clients", colorIndex: 3)
        let tagId = try XCTUnwrap(tag.id)
        try store.addTag(tagId, to: [a, b])

        let deletion = try XCTUnwrap(store.deleteTagKeepingUndo(id: tagId))
        XCTAssertTrue(try store.allTags().isEmpty)

        let restored = try store.restoreTag(deletion)
        XCTAssertEqual(restored.name, "Clients")
        XCTAssertEqual(restored.colorIndex, 3)
        let restoredId = try XCTUnwrap(restored.id)
        XCTAssertEqual(try store.tagMembership(of: [a, b])[restoredId], .on)
        XCTAssertEqual(try store.tagMembership(of: [c])[restoredId], .off)
        XCTAssertNil(try store.deleteTagKeepingUndo(id: 999), "une étiquette inconnue ne rend rien à défaire")
    }

    /// Une étiquette du même nom recréée entre-temps est reprise, plutôt que d'en avoir deux.
    func testRestoringATagReusesOneCreatedMeanwhileWithTheSameName() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        let a = try XCTUnwrap(store.insert(Recording(sourcePath: "/tmp/a.wav", title: "A")).id)
        let tagId = try XCTUnwrap(store.createTag(name: "Clients").id)
        try store.addTag(tagId, to: [a])
        let deletion = try XCTUnwrap(store.deleteTagKeepingUndo(id: tagId))
        let again = try XCTUnwrap(store.createTag(name: "Clients", colorIndex: 5).id)

        let restored = try store.restoreTag(deletion)

        XCTAssertEqual(restored.id, again)
        XCTAssertEqual(try store.allTags().count, 1)
        XCTAssertEqual(try store.tagMembership(of: [a])[again], .on)
    }

    // MARK: - Période de recherche

    private var paris: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = paris
        formatter.timeZone = paris.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.date(from: text)!
    }

    /// Les préréglages sont glissants : « depuis un mois » part d'aujourd'hui, pas du mois
    /// civil précédent, et n'a pas de borne de fin.
    func testPresetPeriodsSlideBackFromNow() {
        var filters = SearchFilters()
        let now = date("2026-03-31 12:00:00.000")

        filters.setPeriod(.month, customStart: now, customEnd: now, now: now, calendar: paris)
        XCTAssertEqual(filters.periodStart, date("2026-02-28 12:00:00.000"))
        XCTAssertNil(filters.periodEnd)

        filters.setPeriod(.week, customStart: now, customEnd: now, now: now, calendar: paris)
        XCTAssertEqual(filters.periodStart, date("2026-03-24 12:00:00.000"))

        filters.setPeriod(.any, customStart: now, customEnd: now, now: now, calendar: paris)
        XCTAssertNil(filters.periodStart)
        XCTAssertNil(filters.periodEnd)
    }

    /// Une plage saisie à l'envers est remise dans l'ordre, et ses deux jours comptent en
    /// entier, jusqu'à la dernière milliseconde que la base enregistre.
    func testCustomPeriodIncludesBothDaysEvenWhenEnteredBackwards() {
        var filters = SearchFilters()

        filters.setPeriod(
            .custom, customStart: date("2026-03-10 15:00:00.000"),
            customEnd: date("2026-03-05 09:00:00.000"), calendar: paris)

        XCTAssertEqual(filters.periodStart, date("2026-03-05 00:00:00.000"))
        XCTAssertEqual(
            try XCTUnwrap(filters.periodEnd).timeIntervalSinceReferenceDate,
            date("2026-03-10 23:59:59.999").timeIntervalSinceReferenceDate, accuracy: 0.0005)
    }

    /// La borne de fin à 23:59:59 laissait de côté une prise de son lancée dans la dernière
    /// seconde du jour : la base garde les millisecondes.
    func testCustomPeriodFindsARecordingFromTheLastSecondOfItsLastDay() throws {
        let store = LibraryStore(database: try AppDatabase.inMemory())
        var late = Recording(sourcePath: "/tmp/late.wav", title: "Budget tardif")
        late.recordedAt = date("2026-03-10 23:59:59.998")
        var next = Recording(sourcePath: "/tmp/next.wav", title: "Budget suivant")
        next.recordedAt = date("2026-03-11 00:00:00.200")
        let lateId = try XCTUnwrap(store.insert(late).id)
        _ = try store.insert(next)
        var filters = SearchFilters()
        filters.query = "Budget"

        filters.setPeriod(
            .custom, customStart: date("2026-03-05 10:00:00.000"),
            customEnd: date("2026-03-10 10:00:00.000"), calendar: paris)

        XCTAssertEqual(try store.searchTitles(filters: filters).map(\.recordingId), [lateId])
    }

    // MARK: - Écran de recherche vide

    /// Une lettre seule n'est pas cherchée : dire « aucun passage ne correspond » ferait
    /// conclure que le mot n'existe pas.
    func testKeywordSearchAsksForMoreCharactersInsteadOfReportingNoMatch() {
        var filters = SearchFilters()
        filters.query = "a"

        XCTAssertEqual(SearchFeedback.keywords(filters: filters, searched: "a"), .needsMoreCharacters)

        filters.folderId = 4
        XCTAssertEqual(
            SearchFeedback.keywords(filters: filters, searched: "a"), .noMatch,
            "avec un filtre, la recherche a lieu : son vide est un vrai vide")
    }

    func testKeywordSearchFeedbackFollowsWhatWasSearched() {
        var filters = SearchFilters()
        XCTAssertEqual(SearchFeedback.keywords(filters: filters, searched: nil), .invitation)

        filters.query = "budget "
        XCTAssertEqual(SearchFeedback.keywords(filters: filters, searched: nil), .awaitingSubmission)
        XCTAssertEqual(SearchFeedback.keywords(filters: filters, searched: "budget"), .noMatch)
    }

    func testMeaningSearchWaitsForSubmissionBeforeReportingNoMatch() {
        XCTAssertEqual(SearchFeedback.meaning(query: "", searched: nil), .invitation)
        XCTAssertEqual(
            SearchFeedback.meaning(query: "hausse des loyers", searched: "loyers"), .awaitingSubmission)
        XCTAssertEqual(
            SearchFeedback.meaning(query: "hausse des loyers", searched: "hausse des loyers"), .noMatch)
    }

    /// 0,31 est un excellent score pour une reformulation : affiché en « 31 % », il faisait
    /// croire à un résultat médiocre.
    func testRelevanceIsMeasuredAgainstTheBestResult() {
        func result(_ id: Int64, _ similarity: Float) -> SemanticIndex.Result {
            SemanticIndex.Result(
                segmentId: id, recordingId: 1, recordingTitle: "R", speakerName: nil, start: 0,
                text: "", similarity: similarity)
        }

        let scores = SemanticIndex.relativeRelevance(of: [result(1, 0.31), result(2, 0.155)])

        XCTAssertEqual(try XCTUnwrap(scores[1]), 1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(scores[2]), 0.5, accuracy: 0.0001)
        XCTAssertTrue(SemanticIndex.relativeRelevance(of: []).isEmpty)
    }
}
