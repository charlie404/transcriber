import Foundation

/// Contenu de la rubrique d'aide.
///
/// Les articles sont décrits en données plutôt qu'en vues : la recherche a besoin du texte
/// brut, et une vue SwiftUI ne se laisse pas interroger. Chaque chaîne passe par
/// `String(localized:)` avec un commentaire, comme le reste de l'interface ; le catalogue
/// `Localizable.xcstrings` reste l'unique surface de traduction de l'application.
///
/// Une clé dont le texte anglais change de sens prend un nouveau nom (suffixe `.v2`) : sous
/// l'ancien nom, la traduction précédente resterait affichée en face d'un texte qui ne dit
/// plus la même chose.
enum HelpContent {

    /// Regroupement affiché dans la barre latérale de l'aide.
    enum Chapter: String, CaseIterable, Identifiable, Hashable {
        case firstSteps, everyday, advanced

        var id: String { rawValue }

        var title: String {
            switch self {
            case .firstSteps:
                return String(
                    localized: "help.chapter.firstSteps", defaultValue: "First Steps",
                    comment: "Help window sidebar, heading of the first group of articles (getting started, importing, recording).")
            case .everyday:
                return String(
                    localized: "help.chapter.everyday", defaultValue: "Everyday Use",
                    comment: "Help window sidebar, heading of the group of articles about daily work: speakers, editing, search, export.")
            case .advanced:
                return String(
                    localized: "help.chapter.advanced", defaultValue: "Going Further",
                    comment: "Help window sidebar, heading of the last group of articles: automation, privacy, shortcuts, troubleshooting.")
            }
        }
    }

    /// Un bloc de contenu dans un article.
    enum Block: Identifiable, Hashable {
        case paragraph(String)
        case heading(String)
        case steps([String])
        case bullets([String])
        case tip(String)
        case caution(String)
        case shortcuts([Shortcut])

        var id: String {
            switch self {
            case .paragraph(let text): return "p:\(text)"
            case .heading(let text): return "h:\(text)"
            case .steps(let items): return "s:\(items.joined())"
            case .bullets(let items): return "b:\(items.joined())"
            case .tip(let text): return "t:\(text)"
            case .caution(let text): return "c:\(text)"
            case .shortcuts(let items): return "k:\(items.map(\.action).joined())"
            }
        }

        /// Texte brut du bloc, pour la recherche.
        var searchableText: String {
            switch self {
            case .paragraph(let text), .heading(let text), .tip(let text), .caution(let text):
                return text
            case .steps(let items), .bullets(let items):
                return items.joined(separator: " ")
            case .shortcuts(let items):
                return items.map(\.action).joined(separator: " ")
            }
        }
    }

    struct Shortcut: Identifiable, Hashable {
        let keys: String
        let action: String
        var id: String { keys + action }
    }

    struct Article: Identifiable, Hashable {
        let id: String
        let chapter: Chapter
        let symbol: String
        let title: String
        let summary: String
        let blocks: [Block]

        /// Tout le texte de l'article, replié pour la recherche.
        var searchableText: String {
            ([title, summary] + blocks.map(\.searchableText)).joined(separator: " ")
        }
    }

    // MARK: - Recherche

    /// Filtre les articles sur un texte libre, sans tenir compte de la casse ni des accents :
    /// « recuperer » doit trouver « récupérer », et la recherche suit la langue de l'interface,
    /// pas celle des transcriptions.
    static func articles(matching query: String) -> [Article] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return all }
        return all.filter {
            $0.searchableText.range(
                of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current) != nil
        }
    }

    static func article(id: String) -> Article? {
        all.first { $0.id == id }
    }

    static func articles(in chapter: Chapter) -> [Article] {
        all.filter { $0.chapter == chapter }
    }

    // MARK: - Articles

    static let all: [Article] = [
        gettingStarted, importing, recording,
        languages, speakers, editing, search, analysis, export, organising,
        automation, privacy, updates, shortcuts, troubleshooting,
    ]

    // MARK: Premiers pas

    static let gettingStarted = Article(
        id: "getting-started",
        chapter: .firstSteps,
        symbol: "sparkles",
        title: String(
            localized: "help.start.title", defaultValue: "Getting Started",
            comment: "Help article title: the very first article, explaining what to do on first launch."),
        summary: String(
            localized: "help.start.summary",
            defaultValue: "Transcribe an audio or video file into text, with each speaker named, entirely on your Mac.",
            comment: "Help article one-line summary, shown under the title in the sidebar and at the top of the article."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.start.intro.v2",
                    defaultValue: "Transcriber turns a recording into a transcript where every sentence is timed and attributed to a speaker. The models run on your Mac and keep working with the Wi-Fi turned off. Your recordings and transcripts stay on the Mac unless you turn on an external analysis service that sends them out, and Transcriber asks you before turning it on.",
                    comment: "Help article \"Getting Started\", opening paragraph explaining what the app does and what stays on the Mac.")),
            .heading(
                String(
                    localized: "help.start.heading.requirements", defaultValue: "What your Mac needs",
                    comment: "Help article \"Getting Started\", heading of the section listing the system requirements.")),
            .bullets([
                String(
                    localized: "help.start.req.mac",
                    defaultValue: "A Mac with Apple silicon and macOS 14 or later. Macs with an Intel processor are not supported.",
                    comment: "Help article \"Getting Started\", requirements bullet: hardware and macOS version."),
                String(
                    localized: "help.start.req.analysis",
                    defaultValue: "For summaries, meeting notes and questions with the model built into macOS: macOS 26 with Apple Intelligence turned on. Without it, an external service chosen in Settings ▸ Analysis can do them.",
                    comment: "Help article \"Getting Started\", requirements bullet: what the language-model analysis needs. Apple Intelligence is Apple's product name, use its official local name."),
                String(
                    localized: "help.start.req.disk",
                    defaultValue: "About 500 MB of disk space for the default models.",
                    comment: "Help article \"Getting Started\", requirements bullet: disk space taken by the default models."),
            ]),
            .heading(
                String(
                    localized: "help.start.heading.models", defaultValue: "Download the models",
                    comment: "Help article \"Getting Started\", heading of the section about downloading the machine-learning models.")),
            .paragraph(
                String(
                    localized: "help.start.models.v2",
                    defaultValue: "The first time you open Transcriber, the Welcome to Transcriber window lists the models it needs, with their size. One click downloads them from Hugging Face with a progress bar, and every file is checked. If an earlier version left models in the former FluidAudio folder, the window can check them and copy them into your workspace instead. To open this window again, choose Help ▸ Welcome to Transcriber. Later, Settings ▸ Models is where you download, remove or move models.",
                    comment: "Help article \"Getting Started\", paragraph about the first-launch welcome window that downloads the models. \"Welcome to Transcriber\" is the window and Help menu item name; Hugging Face and FluidAudio are names, keep them.")),
            .heading(
                String(
                    localized: "help.start.heading.first", defaultValue: "Transcribe your first file",
                    comment: "Help article \"Getting Started\", heading of the section describing the first transcription.")),
            .steps([
                String(
                    localized: "help.start.step.drop",
                    defaultValue: "Drag an audio or video file onto the library, or choose File ▸ Import Files.",
                    comment: "Help article \"Getting Started\", first step of the numbered list: bringing a file in."),
                String(
                    localized: "help.start.step.wait.v2",
                    defaultValue: "Processing starts on its own. The Queue shows the current step, the download of a model that is still missing, and the time left.",
                    comment: "Help article \"Getting Started\", second step: the file is processed automatically, and the Queue shows its progress."),
                String(
                    localized: "help.start.step.open",
                    defaultValue: "Click the file in the library to read the transcript, play it back and correct the speakers.",
                    comment: "Help article \"Getting Started\", third step: opening the finished transcript."),
            ]),
            .tip(
                String(
                    localized: "help.start.tip.language.v2",
                    defaultValue: "If a long recording is in a single language, set that language in Settings ▸ General before importing: a multilingual model that guesses wrong tends to stay wrong for several minutes. For a recording that mixes languages, keep Automatic Detection.",
                    comment: "Help article \"Getting Started\", tip box about setting the transcription language ahead of time, and when not to.")),
            .paragraph(
                String(
                    localized: "help.start.speed.v2",
                    defaultValue: "Expect roughly one minute of processing per hour of audio. The first time the models are used, macOS compiles them for your Mac, which takes about half a minute; this happens again after an update of Transcriber or macOS. On first launch, the welcome window does it in advance and shows Preparing the Models.",
                    comment: "Help article \"Getting Started\", paragraph setting expectations about processing speed and the one-off model compilation. \"Preparing the Models\" is the title shown in the welcome window.")),
        ])

    static let importing = Article(
        id: "importing",
        chapter: .firstSteps,
        symbol: "square.and.arrow.down",
        title: String(
            localized: "help.import.title", defaultValue: "Bringing Files In",
            comment: "Help article title: all the ways to import audio and video into the app."),
        summary: String(
            localized: "help.import.summary",
            defaultValue: "Drag and drop, a whole folder, a watched folder, an online address or the Finder.",
            comment: "Help article one-line summary for the article about importing files."),
        blocks: [
            .bullets([
                String(
                    localized: "help.import.drag.v2",
                    defaultValue: "Drag files or folders onto the library, or onto the Transcriber icon in the Dock. In the Finder, Open With ▸ Transcriber imports a file the same way.",
                    comment: "Help article \"Bringing Files In\", bullet: drag and drop, and the Finder's Open With menu. Use the Finder's own wording for Open With."),
                String(
                    localized: "help.import.menu",
                    defaultValue: "File ▸ Import Files (⌘O) and File ▸ Import Folder (⇧⌘O). A folder is explored down to its last subfolder.",
                    comment: "Help article \"Bringing Files In\", bullet: the File menu commands. Keep the keyboard shortcuts as they are."),
                String(
                    localized: "help.import.watch",
                    defaultValue: "Settings ▸ General ▸ Folder Watching picks up every new file dropped into a folder of your choice.",
                    comment: "Help article \"Bringing Files In\", bullet: the watched folder feature."),
                String(
                    localized: "help.import.url.v2",
                    defaultValue: "File ▸ Import from a URL fetches the audio of an online address once Settings ▸ Automation ▸ Allow Import from a URL is on. It relies on yt-dlp: the same settings install a copy that Transcriber keeps up to date, and Check for Updates only downloads a new version when there is one.",
                    comment: "Help article \"Bringing Files In\", bullet: importing from a web address. yt-dlp is a program name, keep it. \"Check for Updates\" is the button next to the yt-dlp copy in the settings."),
                String(
                    localized: "help.import.finder.v2",
                    defaultValue: "In the Finder, right-click an audio or video file and choose Services ▸ Transcribe with Transcriber.",
                    comment: "Help article \"Bringing Files In\", bullet: the macOS Services menu entry, offered on audio and video files only."),
                String(
                    localized: "help.import.shortcuts.v2",
                    defaultValue: "The Shortcuts app gets three actions: Transcribe a File, Search Transcripts and Export a Transcript.",
                    comment: "Help article \"Bringing Files In\", bullet: the Shortcuts app actions. \"Shortcuts\" is the Apple app name, use its official local name; the three action names are those shown in the Shortcuts app."),
            ]),
            .heading(
                String(
                    localized: "help.import.heading.formats", defaultValue: "Supported formats",
                    comment: "Help article \"Bringing Files In\", heading of the section listing the supported file formats.")),
            .paragraph(
                String(
                    localized: "help.import.formats.v2",
                    defaultValue: "MP3, WAV, M4A, AAC, FLAC, AIFF, CAF, MP4, MOV and M4V open directly. MKV, WebM, AVI, WMV, FLV, OGG/Opus and WMA go through FFmpeg, which comes with Transcriber.",
                    comment: "Help article \"Bringing Files In\", paragraph listing supported media formats. Format names and FFmpeg stay as they are; FFmpeg is included in the app.")),
            .paragraph(
                String(
                    localized: "help.import.video",
                    defaultValue: "A video file is accepted as it is: only its sound is read, and the video itself is never copied.",
                    comment: "Help article \"Bringing Files In\", paragraph about video files.")),
        ])

    static let recording = Article(
        id: "recording",
        chapter: .firstSteps,
        symbol: "record.circle",
        title: String(
            localized: "help.record.title", defaultValue: "Recording",
            comment: "Help article title: recording from the microphone and from system audio."),
        summary: String(
            localized: "help.record.summary",
            defaultValue: "Capture the microphone, the sound of your apps, or both at once on separate channels.",
            comment: "Help article one-line summary for the article about recording."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.record.intro",
                    defaultValue: "Open Record in the sidebar, or press ⇧⌘N. Pick your sources, check that the meters move, and start. The transcript can appear live while you record.",
                    comment: "Help article \"Recording\", opening paragraph. ⇧⌘N is a keyboard shortcut, keep it.")),
            .paragraph(
                String(
                    localized: "help.record.live",
                    defaultValue: "With Show Transcript While Recording, the text appears as you speak, in the transcription language set in Settings ▸ General. Only the last few minutes are shown; the full transcript comes with processing. If live transcription stops, the screen says why.",
                    comment: "Help article \"Recording\", paragraph about the live transcript shown while recording. \"Show Transcript While Recording\" is the switch on the Record screen.")),
            .heading(
                String(
                    localized: "help.record.heading.both", defaultValue: "Recording a call",
                    comment: "Help article \"Recording\", heading of the section about recording both the microphone and the system at once.")),
            .paragraph(
                String(
                    localized: "help.record.both",
                    defaultValue: "With both sources on, your microphone is written to the left channel and your apps to the right one. Each channel is analysed on its own, so the echo of a voice coming out of your speakers is never mistaken for a second person.",
                    comment: "Help article \"Recording\", paragraph explaining the two-channel recording of a call.")),
            .caution(
                String(
                    localized: "help.record.permission.v2",
                    defaultValue: "The microphone is requested the first time you record. macOS files the sound of other apps under Screen Recording: Transcriber records only the sound, never the screen. The Record screen explains this before Request Permission brings up the request, and macOS applies the permission only once you quit and reopen Transcriber. Until then, Record Microphone Only starts right away.",
                    comment: "Help article \"Recording\", warning box about the microphone and Screen Recording permissions. \"Request Permission\" and \"Record Microphone Only\" are button names.")),
            .heading(
                String(
                    localized: "help.record.heading.discreet", defaultValue: "Without a window",
                    comment: "Help article \"Recording\", heading of the section about the menu bar item.")),
            .paragraph(
                String(
                    localized: "help.record.menubar.v2",
                    defaultValue: "The Transcriber icon in the menu bar starts and stops a recording without bringing the window forward. Settings ▸ General ▸ Show Transcriber in the Menu Bar hides it; the icon still stays while a recording started from it is running, so that you can stop it.",
                    comment: "Help article \"Recording\", paragraph about the menu bar item and the setting that hides it.")),
            .paragraph(
                String(
                    localized: "help.record.calls",
                    defaultValue: "Start When a Call Begins, in the menu bar and in Settings ▸ Automation ▸ Call Recording, starts recording once another app has used the microphone for a few seconds, which usually means a call has begun. The recording stops about ten seconds after the call ends. Siri and dictation do not trigger it, and it requires macOS 14.2 or later. Without the Screen Recording permission, only your microphone is recorded. Turning the option off during a recorded call does not stop that recording: it stops with the call.",
                    comment: "Help article \"Recording\", paragraph about recording calls automatically. \"Start When a Call Begins\" is the switch name; Siri is Apple's product name.")),
            .caution(
                String(
                    localized: "help.record.consent",
                    defaultValue: "The first time you turn it on, Transcriber asks you to confirm. Tell the other participants that the call is recorded: in many countries, recording a conversation requires their consent.",
                    comment: "Help article \"Recording\", warning box about consent before recording calls automatically.")),
            .tip(
                String(
                    localized: "help.record.tip.device.v2",
                    defaultValue: "Under Input, System Default follows the input chosen in macOS. If you unplug a headset mid-recording, capture resumes on the new device by itself and the recording is not cut. A microphone you chose that is no longer connected is forgotten, and the system default input is used instead.",
                    comment: "Help article \"Recording\", tip about the input device choice and changing device during a recording. \"Input\" and \"System Default\" are the names shown on the Record screen.")),
            .paragraph(
                String(
                    localized: "help.record.alerts",
                    defaultValue: "While you record, the screen warns when a source stops delivering sound or when the disk is almost full. If nothing more can be written, for example on a full disk, Stop Now ends the recording at once. When a recording with system audio ends without any sound from the other apps, a reminder asks you to check the Screen Recording permission.",
                    comment: "Help article \"Recording\", paragraph about the warnings shown during a recording. \"Stop Now\" is a button name.")),
            .paragraph(
                String(
                    localized: "help.record.recovery",
                    defaultValue: "Your Mac stays awake while recording and while a transcript is being made, so a long job does not stop when the screen goes dark. Closing the lid still puts the Mac to sleep.",
                    comment: "Help article \"Recording\", paragraph about the Mac staying awake.")),
            .paragraph(
                String(
                    localized: "help.record.crash.v2",
                    defaultValue: "If Transcriber quits or crashes while recording, or a recording cannot be finished properly, the audio is not lost: it is already on disk. Transcriber repairs it and lists what it found: tick the recordings to Add to Library or to delete, or choose Decide Later to be asked again at the next launch. The last few seconds may be missing.",
                    comment: "Help article \"Recording\", paragraph about recovering an interrupted recording. \"Add to Library\" and \"Decide Later\" are button names.")),
        ])

    // MARK: Au quotidien

    static let languages = Article(
        id: "languages",
        chapter: .everyday,
        symbol: "globe",
        title: String(
            localized: "help.lang.title", defaultValue: "Languages",
            comment: "Help article title: how the app handles interface, transcription and analysis languages."),
        summary: String(
            localized: "help.lang.summary",
            defaultValue: "Three languages live side by side, and they are deliberately kept apart.",
            comment: "Help article one-line summary for the article about languages."),
        blocks: [
            .bullets([
                String(
                    localized: "help.lang.ui.v2",
                    defaultValue: "The interface follows your system language. Settings ▸ General ▸ Interface Language forces another one, and Transcriber then offers to restart. A recording in progress is stopped and added to the library first, and transcriptions in progress or waiting are interrupted, then offered again at the next launch.",
                    comment: "Help article \"Languages\", bullet about the interface language and what the restart interrupts."),
                String(
                    localized: "help.lang.transcript",
                    defaultValue: "The transcript and the speakers follow the language spoken in the file, detected or set in Settings ▸ General.",
                    comment: "Help article \"Languages\", bullet about the transcription language."),
                String(
                    localized: "help.lang.analysis",
                    defaultValue: "A summary, a report, a title or keywords come out in the language of the transcript, and an answer comes back in the language of your question.",
                    comment: "Help article \"Languages\", bullet about the language of the analysis results."),
            ]),
            .paragraph(
                String(
                    localized: "help.lang.example",
                    defaultValue: "A German interview therefore gives you a German report, even if your interface is in English.",
                    comment: "Help article \"Languages\", paragraph giving a concrete example of the rule above.")),
            .heading(
                String(
                    localized: "help.lang.heading.drift", defaultValue: "When the model changes language",
                    comment: "Help article \"Languages\", heading of the section about language drift during transcription.")),
            .paragraph(
                String(
                    localized: "help.lang.drift",
                    defaultValue: "A multilingual model sometimes slips into another language mid-recording and stays there, because the text it has just produced keeps the mistake alive. Transcriber spots those passages and transcribes them again on their own, away from the faulty context. Passages genuinely spoken in another language are kept.",
                    comment: "Help article \"Languages\", paragraph explaining the language repair pass.")),
            .tip(
                String(
                    localized: "help.lang.tip.set.v2",
                    defaultValue: "Set the language only when the whole recording is in it: passages in another language would be transcribed as if they were in that one. For a long recording in a single language, setting it is the most effective thing you can do. Settings ▸ General warns when the chosen model does not cover the language you set.",
                    comment: "Help article \"Languages\", tip about when to set the transcription language explicitly.")),
        ])

    static let speakers = Article(
        id: "speakers",
        chapter: .everyday,
        symbol: "person.2",
        title: String(
            localized: "help.speakers.title", defaultValue: "Speakers",
            comment: "Help article title: separating, naming and correcting speakers."),
        summary: String(
            localized: "help.speakers.summary",
            defaultValue: "Name, merge, split and recognise the voices from one file to the next.",
            comment: "Help article one-line summary for the article about speakers."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.speakers.intro",
                    defaultValue: "Transcriber tells voices apart on its own, but it cannot know who they belong to. The Speakers panel, on the right of a transcript, is where you correct that in a few clicks.",
                    comment: "Help article \"Speakers\", opening paragraph.")),
            .bullets([
                String(
                    localized: "help.speakers.rename.v2",
                    defaultValue: "Double-click a name to rename a speaker everywhere in the file at once. If that speaker has a voiceprint of its own, Transcriber then offers to recognise the voice in your next files.",
                    comment: "Help article \"Speakers\", bullet about renaming, and the offer to remember the voice that follows."),
                String(
                    localized: "help.speakers.merge",
                    defaultValue: "Select two speakers and choose Merge when the same person was split in two.",
                    comment: "Help article \"Speakers\", bullet about merging two speakers."),
                String(
                    localized: "help.speakers.split.v2",
                    defaultValue: "Select the wrong passages in the transcript with ⌘-click or ⇧-click, then Split to move them to a new speaker. A plain click on a word only moves playback there.",
                    comment: "Help article \"Speakers\", bullet about selecting passages and splitting one speaker into two. Keep the ⌘ and ⇧ symbols."),
                String(
                    localized: "help.speakers.assign",
                    defaultValue: "Select passages and a speaker, then Assign to hand those passages over.",
                    comment: "Help article \"Speakers\", bullet about reassigning segments to another speaker."),
            ]),
            .paragraph(
                String(
                    localized: "help.speakers.undo.v2",
                    defaultValue: "Every one of these corrections can be undone with ⌘Z and redone with ⇧⌘Z, including a merge.",
                    comment: "Help article \"Speakers\", paragraph about undo and redo. ⌘Z and ⇧⌘Z are the standard shortcuts.")),
            .heading(
                String(
                    localized: "help.speakers.heading.library", defaultValue: "Recognising a voice again",
                    comment: "Help article \"Speakers\", heading of the section about the voice library.")),
            .paragraph(
                String(
                    localized: "help.speakers.library.v2",
                    defaultValue: "To have a person recognised in your next files, right-click the speaker and choose Identify as a Known Person, or choose Remember Voice when Transcriber offers it after a rename. A speaker that comes from a split, or whose voice was mixed with someone else's, has no voiceprint of its own: it is linked to the person by name only and will not be recognised later. People lists everyone Transcriber has learned; a profile can be renamed or deleted there, and Erase All deletes the whole voice library in one action.",
                    comment: "Help article \"Speakers\", paragraph about enrolling a voice into the voice library. \"Identify as a Known Person\" and \"Remember Voice\" are command names, \"People\" is the sidebar item.")),
            .heading(
                String(
                    localized: "help.speakers.heading.tuning", defaultValue: "When the count is wrong",
                    comment: "Help article \"Speakers\", heading of the section about tuning diarization settings.")),
            .paragraph(
                String(
                    localized: "help.speakers.tuning.v2",
                    defaultValue: "If too many or too few speakers were found, open Diarization above the transcript: state the expected number of speakers, or move the clustering threshold, then choose Re-run Diarization Only. Raise the threshold if one person is split into several; lower it if two people are merged into one. Turns shorter than Minimum Turn Length are not kept as separate turns, and two turns of the same speaker separated by a silence shorter than Minimum Silence Gap are joined.",
                    comment: "Help article \"Speakers\", paragraph about the diarization settings sheet. \"Re-run Diarization Only\", \"Minimum Turn Length\" and \"Minimum Silence Gap\" are names shown in that sheet.")),
            .paragraph(
                String(
                    localized: "help.speakers.rerun",
                    defaultValue: "The diarization then runs in the queue, where you can follow it and cancel it, and the values you chose are kept for this file. The speakers are computed again from the current text: names follow the speakers who speak at the same moments, but merges, splits, reassignments and passages marked as reviewed are replaced. If the transcript carries corrections, Transcriber lists them and asks first.",
                    comment: "Help article \"Speakers\", paragraph about what re-running the diarization replaces and keeps.")),
        ])

    static let editing = Article(
        id: "editing",
        chapter: .everyday,
        symbol: "pencil.line",
        title: String(
            localized: "help.edit.title", defaultValue: "Editing a Transcript",
            comment: "Help article title: correcting the text while listening."),
        summary: String(
            localized: "help.edit.summary",
            defaultValue: "Listen, correct, annotate and find your way back, without losing the timings.",
            comment: "Help article one-line summary for the article about editing."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.edit.playback.v2",
                    defaultValue: "Playback follows the text word by word. Click a word to jump there, and use the speed control from 0.5× to 3×. The pitch is corrected, so a voice stays natural at double speed.",
                    comment: "Help article \"Editing a Transcript\", paragraph about synchronised playback.")),
            .paragraph(
                String(
                    localized: "help.edit.text.v2",
                    defaultValue: "Double-click a passage to edit its text in place. With keyboard navigation turned on in System Settings ▸ Keyboard, Tab moves from passage to passage and Return opens the one that has the focus. What you type is saved as soon as you leave the passage: another passage, another file, a click elsewhere or opening the previous versions. ⌘Return saves too, and Escape cancels the edit. Timings are kept, so a corrected transcript still lines up with the audio and still exports as subtitles.",
                    comment: "Help article \"Editing a Transcript\", paragraph about editing the text of a passage. \"System Settings ▸ Keyboard\" is the macOS path and \"keyboard navigation\" its option: use the official local wording.")),
            .bullets([
                String(
                    localized: "help.edit.find",
                    defaultValue: "Find and Replace (⌥⌘F) works across the whole file and accepts regular expressions.",
                    comment: "Help article \"Editing a Transcript\", bullet about find and replace."),
                String(
                    localized: "help.edit.marks",
                    defaultValue: "Bookmarks (⇧⌘B) and comments are anchored to an instant, and chapters can be generated from the pauses.",
                    comment: "Help article \"Editing a Transcript\", bullet about bookmarks, comments and chapters."),
                String(
                    localized: "help.edit.review.v2",
                    defaultValue: "The Review tab walks only through the passages the model was unsure about. Mark as Reviewed takes a passage out of the list and Back to Review puts it back; a passage you correct or reassign leaves the list by itself.",
                    comment: "Help article \"Editing a Transcript\", bullet about the Review tab of the inspector. \"Mark as Reviewed\" and \"Back to Review\" are button names."),
                String(
                    localized: "help.edit.pedal",
                    defaultValue: "A USB foot pedal can drive play, pause and rewind while you keep both hands on the keyboard.",
                    comment: "Help article \"Editing a Transcript\", bullet about USB foot pedal support."),
            ]),
            .paragraph(
                String(
                    localized: "help.edit.undo",
                    defaultValue: "⌘Z undoes the last correction and ⇧⌘Z redoes it: text, speakers, markers and chapters, identifications, Detach from Profile, Replace All and review marks. While the file is being processed, the transcript is read-only: corrections, Undo and Redo are refused but the history is kept, and markers and chapters stay editable.",
                    comment: "Help article \"Editing a Transcript\", paragraph about undo, redo and the read-only state during processing. \"Detach from Profile\" and \"Replace All\" are command names.")),
            .paragraph(
                String(
                    localized: "help.edit.notes",
                    defaultValue: "The Notes tab of the inspector holds free-form notes about the recording: who called the meeting, what is left to check, a case number. They are saved as you type, they are searchable from the library, and they travel with the transcript into Markdown and JSON exports.",
                    comment: "Help article \"Editing a Transcript\", paragraph about the free-form notes tab.")),
            .paragraph(
                String(
                    localized: "help.edit.layout",
                    defaultValue: "When the pane is too narrow, the inspector folds away and the Inspector button shows it over the text. Drag its left edge to change its width. In a very narrow pane, Diarization and Export move into the More menu.",
                    comment: "Help article \"Editing a Transcript\", paragraph about the inspector and the toolbar in a narrow pane. \"Inspector\", \"Diarization\", \"Export\" and \"More\" are button names.")),
            .tip(
                String(
                    localized: "help.edit.tip.uncertain",
                    defaultValue: "Turn on Settings ▸ General ▸ Flag Low-Confidence Words to see at a glance where the model hesitated.",
                    comment: "Help article \"Editing a Transcript\", tip about the uncertain-words setting.")),
            .heading(
                String(
                    localized: "help.edit.heading.versions", defaultValue: "Transcribing again and previous versions",
                    comment: "Help article \"Editing a Transcript\", heading of the section about reprocessing and restoring an earlier version of the transcript.")),
            .paragraph(
                String(
                    localized: "help.edit.versions",
                    defaultValue: "Reprocess, Re-run Diarization Only and a new choice in Track and Channels replace the transcript. When it carries your corrections, Transcriber lists them and asks first, even after a reprocessing that failed or was cancelled. The replaced version is kept: More ▸ Restore Previous Version brings it back. Restoring sets the current version aside in turn, so it can be undone the same way. Transcriber keeps the three most recent versions, plus the latest one that carried corrections.",
                    comment: "Help article \"Editing a Transcript\", paragraph about the confirmation before replacing a corrected transcript and about restoring previous versions. \"Reprocess\", \"Re-run Diarization Only\", \"Track and Channels\" and \"Restore Previous Version\" are command names.")),
        ])

    static let search = Article(
        id: "search",
        chapter: .everyday,
        symbol: "magnifyingglass",
        title: String(
            localized: "help.search.title", defaultValue: "Searching",
            comment: "Help article title: full-text and meaning-based search."),
        summary: String(
            localized: "help.search.summary",
            defaultValue: "Find a sentence by its words, or by what it meant.",
            comment: "Help article one-line summary for the article about search."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.search.fulltext.v2",
                    defaultValue: "Search in the sidebar looks through every transcript, note and title at once and answers as you type, from two characters. Matching titles are listed under Recordings. Filters narrow the search to a folder and its subfolders, a tag, a speaker, a language or a date: a period counted back from today, or a range whose first and last days count in full.",
                    comment: "Help article \"Searching\", paragraph about full-text search and its filters. \"Recordings\" is the name of the results section listing titles.")),
            .heading(
                String(
                    localized: "help.search.heading.meaning", defaultValue: "Searching by meaning",
                    comment: "Help article \"Searching\", heading of the section about semantic search.")),
            .paragraph(
                String(
                    localized: "help.search.meaning.v2",
                    defaultValue: "By Meaning finds a passage when you no longer remember the exact words: ask for “funding of the tramways” and it surfaces the moment it was discussed, whatever wording was used. Type your question and press Return; while you change it, the previous results stay visible, dimmed. The languages it covers depend on macOS and are listed on the screen (on macOS 27: English, French, German, Italian, Portuguese and Spanish). When nothing is found, the screen says why. The index stays on your Mac.",
                    comment: "Help article \"Searching\", paragraph about semantic search. The quoted example query can be adapted to something natural in the target language.")),
            .tip(
                String(
                    localized: "help.search.tip.index.v2",
                    defaultValue: "The index keeps itself up to date: every finished transcription is indexed. Index Now appears only when some transcripts are not indexed yet, and it indexes only the files that are new, reprocessed or corrected. Transcripts in a language that is not covered are found by keywords only.",
                    comment: "Help article \"Searching\", tip about how the semantic index is kept up to date. \"Index Now\" is a button name.")),
        ])

    static let analysis = Article(
        id: "analysis",
        chapter: .everyday,
        symbol: "wand.and.stars",
        title: String(
            localized: "help.analysis.title", defaultValue: "Summaries and Reports",
            comment: "Help article title: the local language-model features."),
        summary: String(
            localized: "help.analysis.summary.v2",
            defaultValue: "Summarise, list the decisions, suggest a title, translate and ask questions, with the model built into macOS or a service you choose.",
            comment: "Help article one-line summary for the article about analysis with a language model."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.analysis.intro.v2",
                    defaultValue: "The Analysis tab of the inspector writes a summary and meeting notes (decisions, action items and open questions), suggests a title and keywords, and translates the whole transcript. The Chat tab answers your questions about the file. By default the model built into macOS does this on your Mac; it needs macOS 26 with Apple Intelligence turned on. At the top of both tabs, a line names the engine that answers and says whether the transcript leaves your Mac.",
                    comment: "Help article \"Summaries and Reports\", opening paragraph. \"Analysis\" and \"Chat\" are inspector tab names; Apple Intelligence is Apple's product name, use its official local name.")),
            .paragraph(
                String(
                    localized: "help.analysis.results",
                    defaultValue: "A suggested title can be applied in one click, and its keywords added as tags. A translation opens in its own window, to copy or save as a text file; the transcript itself is not changed. Stop interrupts the analysis in progress. When a transcript is too long to be read in full, the result says which share was read, and an answer cut short at the engine's length limit says so too.",
                    comment: "Help article \"Summaries and Reports\", paragraph about title suggestions, translations, the Stop button and the notices about partial reading.")),
            .paragraph(
                String(
                    localized: "help.analysis.coverage",
                    defaultValue: "The model of macOS does not support every language. When it does not support the language of the file, the panel warns you before you start. In the Translate menu, the target languages it does not support are listed apart, under Not Supported by the macOS Model, and their translation carries the same warning.",
                    comment: "Help article \"Summaries and Reports\", paragraph about languages the macOS model does not support. \"Translate\" is a menu name and \"Not Supported by the macOS Model\" a section of that menu.")),
            .paragraph(
                String(
                    localized: "help.analysis.language",
                    defaultValue: "The result comes out in the language of the transcript, and an answer in the language of your question, never in the language of the interface.",
                    comment: "Help article \"Summaries and Reports\", paragraph about which language the output uses.")),
            .paragraph(
                String(
                    localized: "help.analysis.persisted.v2",
                    defaultValue: "A summary and meeting notes are kept with the recording: they come back when you reopen the file. The summary can be edited in place and travels with the transcript into exports; asking for a new one when you edited the old one asks for confirmation first.",
                    comment: "Help article \"Summaries and Reports\", paragraph about the summary and meeting notes being stored with the recording.")),
            .paragraph(
                String(
                    localized: "help.analysis.chat",
                    defaultValue: "The Chat tab keeps its conversations with the recording, so you can come back to them later. Each conversation remembers its earlier turns, so a follow-up question can build on them, and an answer that arrives after you switched conversations goes into the one where you asked. A question left unanswered, after a failure or Stop, can be sent again with Ask Again. Deleting a conversation asks for confirmation and keeps the recording and the other conversations.",
                    comment: "Help article \"Summaries and Reports\", paragraph about the Chat tab and its conversations. \"Stop\" and \"Ask Again\" are button names.")),
            .paragraph(
                String(
                    localized: "help.analysis.moments",
                    defaultValue: "The model receives the transcript with its timings, so it can point at a moment. When it does, the moment becomes a link: click it and playback jumps there. A moment that matches nothing in the recording stays plain text rather than sending you nowhere.",
                    comment: "Help article \"Summaries and Reports\", paragraph about clickable cited moments.")),
            .paragraph(
                String(
                    localized: "help.analysis.speakerNames",
                    defaultValue: "Speakers ▸ Name from Context reads the names people say to each other and proposes one per speaker. A name that never appears in the transcript is refused, and nothing is written until you tick it.",
                    comment: "Help article \"Summaries and Reports\", paragraph about naming speakers from what is said.")),
            .caution(
                String(
                    localized: "help.analysis.external.v2",
                    defaultValue: "Settings ▸ Analysis ▸ External Service can hand these analyses to Ollama, to Claude or OpenAI with an API key, or to Claude Code or Codex CLI with your own account. It is off by default. Turning on a service that sends transcripts outside your Mac asks for confirmation and names where they go. Once it is on, it answers instead of the model of macOS; the analysis panels say so, and the badge at the bottom of the sidebar names the destination. Each provider keeps its own API key, stored in the Keychain. Ollama pointed at your own Mac keeps everything on it.",
                    comment: "Help article \"Summaries and Reports\", warning box about the optional external analysis service. Ollama, Claude, OpenAI, Claude Code and Codex CLI are product names; Keychain is the macOS name, use its official local wording.")),
        ])

    static let export = Article(
        id: "export",
        chapter: .everyday,
        symbol: "square.and.arrow.up",
        title: String(
            localized: "help.export.title", defaultValue: "Exporting",
            comment: "Help article title: exporting a transcript to other formats."),
        summary: String(
            localized: "help.export.summary",
            defaultValue: "Subtitles, documents, spreadsheets, editing timelines and your own templates.",
            comment: "Help article one-line summary for the article about exporting."),
        blocks: [
            .bullets([
                String(
                    localized: "help.export.text",
                    defaultValue: "TXT, Markdown, DOCX and PDF for a document to read or hand over.",
                    comment: "Help article \"Exporting\", bullet listing the document formats."),
                String(
                    localized: "help.export.subtitles",
                    defaultValue: "SRT and WebVTT for subtitles, Final Cut Pro XML and Premiere markers for an editing timeline.",
                    comment: "Help article \"Exporting\", bullet listing the subtitle and video-editing formats."),
                String(
                    localized: "help.export.data",
                    defaultValue: "JSON, CSV, TSV and RTTM when another program is going to read the result.",
                    comment: "Help article \"Exporting\", bullet listing the machine-readable formats."),
            ]),
            .paragraph(
                String(
                    localized: "help.export.options.v2",
                    defaultValue: "Before exporting you can leave out the speakers or the timecodes, or start a new paragraph at each speaker turn; options a format does not use are dimmed. Filler words are not removed at export: Settings ▸ Text ▸ Remove Filler Words takes them out during transcription, with a list of one-word hesitations for the language of the transcript.",
                    comment: "Help article \"Exporting\", paragraph about the export options, and where filler words are removed instead. \"Remove Filler Words\" is a setting name.")),
            .paragraph(
                String(
                    localized: "help.export.templates.v2",
                    defaultValue: "A template sets the exact shape of a text export once. Three are built in. To add your own, turn on Use a Template, choose Open the Templates Folder and put a text file in that folder of your workspace: its name becomes the template name, and its extension that of the export. The sheet lists the variables a template can use. Your templates also appear in File ▸ Export Selection, which reads the folder again each time you come back to Transcriber.",
                    comment: "Help article \"Exporting\", paragraph about built-in and custom export templates. \"Use a Template\" and \"Open the Templates Folder\" are names shown in the export sheet.")),
            .paragraph(
                String(
                    localized: "help.export.batch",
                    defaultValue: "File ▸ Export Selection exports the finished transcripts you selected; with nothing selected, it exports those the list currently shows. If files with the same name are already in the chosen folder, Transcriber asks whether to replace them or keep both.",
                    comment: "Help article \"Exporting\", paragraph about exporting several recordings at once.")),
            .paragraph(
                String(
                    localized: "help.export.automatic",
                    defaultValue: "Settings ▸ Automation ▸ Automatic Export writes every finished transcript to a folder you choose, for example a notes vault. The file name follows a template, and the same file is rewritten rather than duplicated when you rename a recording. It is off until you turn it on.",
                    comment: "Help article \"Exporting\", paragraph about automatic export to a folder.")),
        ])

    static let organising = Article(
        id: "organising",
        chapter: .everyday,
        symbol: "folder",
        title: String(
            localized: "help.org.title", defaultValue: "Organising Your Library",
            comment: "Help article title: folders, tags and housekeeping."),
        summary: String(
            localized: "help.org.summary",
            defaultValue: "Folders, tags, filters, and how to free up disk space without losing text.",
            comment: "Help article one-line summary for the article about organising the library."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.org.folders.v2",
                    defaultValue: "Create folders in the sidebar and drag recordings into them; folders can be nested. Move To lists subfolders too. Drag a folder onto another one to nest it, onto Library to bring it back to the top, or choose Move to Top Level. Files you import or drop while a folder is shown go into it. Deleting a folder never deletes its recordings, and Edit ▸ Undo brings the folder back.",
                    comment: "Help article \"Organising Your Library\", paragraph about folders. \"Move To\", \"Library\" and \"Move to Top Level\" are names shown in the app; Edit ▸ Undo is the standard macOS menu item.")),
            .paragraph(
                String(
                    localized: "help.org.tags",
                    defaultValue: "Tags cut across folders: a file can carry several, and clicking one lists everything that carries it. The Tag menu ticks the tags a file already carries; choose a ticked tag to remove it from that file or from the whole selection. Files you import or drop while a tag is shown receive it. Deleting a tag can be undone with Edit ▸ Undo, which puts it back on the same recordings.",
                    comment: "Help article \"Organising Your Library\", paragraph about tags. \"Tag\" is the name of the context menu.")),
            .paragraph(
                String(
                    localized: "help.org.selection",
                    defaultValue: "Shift-click or Command-click to take several files at once: the context menu, the buttons in the right-hand pane and the Delete key then apply to the whole selection. Dragging any file of a selection onto a folder files them all.",
                    comment: "Help article \"Organising Your Library\", paragraph about selecting several recordings and acting on them together.")),
            .paragraph(
                String(
                    localized: "help.org.transcribe",
                    defaultValue: "Transcribe only processes the files that are not finished, and Transcribe Again redoes the finished ones. Both ask first when they would replace your corrections, including for a file whose new transcription failed, and a copy of the current version is kept. When the selection mixes both kinds, the selection pane groups them under a Transcribe menu.",
                    comment: "Help article \"Organising Your Library\", paragraph about transcribing and transcribing again from the library. \"Transcribe\" and \"Transcribe Again\" are command names.")),
            .paragraph(
                String(
                    localized: "help.org.renameFolder",
                    defaultValue: "Double-click a folder in the sidebar to rename it. Press Return to confirm, Escape to leave the name as it was.",
                    comment: "Help article \"Organising Your Library\", paragraph about renaming a folder in place.")),
            .paragraph(
                String(
                    localized: "help.org.filters",
                    defaultValue: "Above the list, the filter shows only what is waiting, running, done or failed.",
                    comment: "Help article \"Organising Your Library\", paragraph about the status filter.")),
            .heading(
                String(
                    localized: "help.org.heading.space", defaultValue: "Freeing up space",
                    comment: "Help article \"Organising Your Library\", heading of the section about disk space.")),
            .paragraph(
                String(
                    localized: "help.org.space.v2",
                    defaultValue: "The normalised audio of a file is what takes the room. More ▸ Delete Audio, Keep Text asks first, then deletes Transcriber's working copies of the audio and keeps the transcript, its speakers, notes and analyses. The original of an imported file is never touched. The original of a file recorded or downloaded by Transcriber is deleted only if you choose to delete it too, and playback then stops for good. For a format that only FFmpeg reads (MKV, WebM, OGG…), playback stops until the file is processed again.",
                    comment: "Help article \"Organising Your Library\", paragraph about deleting the audio while keeping the transcript. \"Delete Audio, Keep Text\" is a command name.")),
            .paragraph(
                String(
                    localized: "help.org.retention",
                    defaultValue: "Settings ▸ Privacy ▸ Retention deletes the working copies of the audio past an age you choose. It applies at launch and once a day, keeps the transcripts, and never touches your imported originals or the recordings made with Transcriber. Apply Now asks for confirmation.",
                    comment: "Help article \"Organising Your Library\", paragraph about the automatic deletion of old audio. \"Retention\" is a settings section and \"Apply Now\" a button.")),
        ])

    // MARK: Aller plus loin

    static let automation = Article(
        id: "automation",
        chapter: .advanced,
        symbol: "gearshape.2",
        title: String(
            localized: "help.auto.title", defaultValue: "Automation",
            comment: "Help article title: watched folders, Shortcuts, scripts, command line."),
        summary: String(
            localized: "help.auto.summary",
            defaultValue: "Let Transcriber work on its own, or drive it from another program.",
            comment: "Help article one-line summary for the article about automation."),
        blocks: [
            .bullets([
                String(
                    localized: "help.auto.watch.v2",
                    defaultValue: "A watched folder, set in Settings ▸ General ▸ Folder Watching, imports every file dropped into it while Transcriber is running, and transcribes it when Start Transcription on Import is on. If the folder disappears or can no longer be read, a notification says so and Settings ▸ General shows the problem. A folder inside the workspace, or one Transcriber cannot read, is refused when you choose it, and the current watch goes on.",
                    comment: "Help article \"Automation\", bullet about the watched folder. \"Folder Watching\" and \"Start Transcription on Import\" are setting names."),
                String(
                    localized: "help.auto.script",
                    defaultValue: "A post-processing script runs at the end of each file, with the transcript as its input.",
                    comment: "Help article \"Automation\", bullet about the post-processing script."),
                String(
                    localized: "help.auto.shortcuts.v2",
                    defaultValue: "In the Shortcuts app, Transcribe a File imports the file if needed and returns its text once processing is over. A file already in the library that failed is transcribed again, and the action fails if the job is cancelled. Search Transcripts finds passages. Export a Transcript prefers a recording whose title matches exactly, and when it returns nothing it says why: not finished yet, no speech, failed or cancelled.",
                    comment: "Help article \"Automation\", bullet about the Shortcuts app actions. \"Shortcuts\" is the Apple app name, use its official local name; the three action names are those shown in the Shortcuts app."),
                String(
                    localized: "help.auto.pedal.v2",
                    defaultValue: "A USB foot pedal, set up in Settings ▸ Audio ▸ Transcription Foot Pedal, drives playback. The settings show whether the pedal is connected, and no permission is requested. Each pedal can play/pause, skip back, skip forward or pause; Pause never restarts playback.",
                    comment: "Help article \"Automation\", bullet about the foot pedal and its actions."),
            ]),
            .heading(
                String(
                    localized: "help.auto.heading.cli", defaultValue: "Command line and agents",
                    comment: "Help article \"Automation\", heading of the section about the CLI and the MCP server.")),
            .paragraph(
                String(
                    localized: "help.auto.cli.v2",
                    defaultValue: "The transcriber command drives the same engine from Terminal, for batch work and for chaining with other programs. Install it with Transcriber ▸ Install Command Line Tool; macOS may ask for an administrator password. It writes /usr/local/bin/transcriber, a small script that runs the tool inside the application. If Transcriber runs from its disk image or has not been moved since it was downloaded, move it to the Applications folder first. Settings ▸ Automation ▸ Command Line Tool shows whether the command is installed, updates it and removes it.",
                    comment: "Help article \"Automation\", paragraph about installing the command line tool. \"transcriber\" is the command name and /usr/local/bin/transcriber a path, keep them as they are; Terminal is the macOS app name.")),
            .paragraph(
                String(
                    localized: "help.auto.mcp",
                    defaultValue: "Settings ▸ Automation ▸ MCP Server gives a command and a JSON configuration, ready to copy, that connect a local agent to your library, with the full path of the command and the path of your workspace. The agent talks to Transcriber over standard input and output; no network socket is opened. The command and the agent server are in English and are not translated: they are meant for programs.",
                    comment: "Help article \"Automation\", paragraph about connecting a local agent through the MCP server. MCP and JSON stay as they are.")),
        ])

    static let privacy = Article(
        id: "privacy",
        chapter: .advanced,
        symbol: "lock.shield",
        title: String(
            localized: "help.privacy.title", defaultValue: "Privacy and Your Data",
            comment: "Help article title: what leaves the Mac and where files are stored."),
        summary: String(
            localized: "help.privacy.summary",
            defaultValue: "What stays on your Mac, where it is written, and how to erase it.",
            comment: "Help article one-line summary for the article about privacy."),
        blocks: [
            .bullets([
                String(
                    localized: "help.privacy.content",
                    defaultValue: "Your recordings, transcripts and voiceprints stay on your Mac. The one exception is an external analysis service you turn on in Settings ▸ Analysis: it receives the transcripts you analyse, and Transcriber asks before turning on a service that sends them out of the Mac.",
                    comment: "Help article \"Privacy and Your Data\", bullet about what stays on the Mac and the single exception."),
                String(
                    localized: "help.privacy.offline.v2",
                    defaultValue: "Once the models are downloaded, transcription, speaker separation, editing, keyword search and analysis with the model of macOS work without a network connection.",
                    comment: "Help article \"Privacy and Your Data\", bullet about what works offline."),
                String(
                    localized: "help.privacy.telemetry",
                    defaultValue: "No account, no telemetry, no identifier of any kind is sent.",
                    comment: "Help article \"Privacy and Your Data\", bullet about the absence of telemetry."),
                String(
                    localized: "help.privacy.network.v2",
                    defaultValue: "The network is used only for what you ask for: downloading a model, installing or updating the yt-dlp downloader, fetching a media file whose address you paste, an external analysis service you turn on yourself, and checking for new versions of Transcriber.",
                    comment: "Help article \"Privacy and Your Data\", bullet listing the network uses. yt-dlp is a program name, keep it."),
            ]),
            .paragraph(
                String(
                    localized: "help.privacy.disclosure",
                    defaultValue: "Settings ▸ Privacy lists every connection the app can open, the address it reaches, what triggers it and the setting that turns it off. The command “transcriber network” prints the same list.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about the outgoing connections table.")),
            .paragraph(
                String(
                    localized: "help.privacy.report",
                    defaultValue: "Help ▸ Report a Problem opens a form on GitHub in your browser; Transcriber itself sends nothing. The diagnostic log you can attach contains no transcript, and the paths in your home folder start with ~.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about reporting a problem. GitHub is a name; keep the ~ character as it is.")),
            .paragraph(
                String(
                    localized: "help.privacy.workspace.v2",
                    defaultValue: "Transcripts, voiceprints, normalised audio and models all live in a single workspace folder. Settings ▸ Privacy shows it, opens it and moves it. Your original files are never copied out of where you keep them. Installing the transcriber command writes one file outside the workspace, /usr/local/bin/transcriber, and only when you ask for it.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about the workspace folder. \"transcriber\" is the command name and /usr/local/bin/transcriber a path, keep them as they are.")),
            .paragraph(
                String(
                    localized: "help.privacy.move",
                    defaultValue: "Moving the workspace is refused while a recording or a transcription is running. During the copy, the windows are veiled: nothing can be changed, recorded or imported until it ends. The size shown under the folder counts the database, the audio, the recordings, the models and the other files.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about moving the workspace folder.")),
            .paragraph(
                String(
                    localized: "help.privacy.erase.v2",
                    defaultValue: "People ▸ Erase All deletes every stored voiceprint in one action. Delete Permanently erases a recording's transcript, its notes and Transcriber's copies of the audio for good. The original of an imported file stays where it is on your disk; a file recorded or downloaded by Transcriber is deleted too.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about erasing data. \"Erase All\" and \"Delete Permanently\" are command names.")),
        ])

    /// Mises à jour et mentions : aucun autre article ne les accueillait, et l'utilisateur qui
    /// cherche « licence » ou « mise à jour » doit trouver une réponse dans l'aide.
    static let updates = Article(
        id: "updates",
        chapter: .advanced,
        symbol: "arrow.down.circle",
        title: String(
            localized: "help.updates.title", defaultValue: "Updates and Licenses",
            comment: "Help article title: how new versions are installed, and where the licenses of the included components are."),
        summary: String(
            localized: "help.updates.summary",
            defaultValue: "How new versions of Transcriber arrive, and the licenses of what it is built on.",
            comment: "Help article one-line summary for the article about updates and licenses."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.updates.check",
                    defaultValue: "Transcriber ▸ Check for Updates looks for a new version at any time. On the second launch, Transcriber asks whether it should check automatically. Settings ▸ General ▸ Updates keeps that choice, with Check for Updates Automatically, Download and Install Updates Automatically, and Check Now.",
                    comment: "Help article \"Updates and Licenses\", paragraph about checking for updates. \"Check for Updates\" is the application menu item; the other names are those of Settings > General > Updates.")),
            .paragraph(
                String(
                    localized: "help.updates.install",
                    defaultValue: "A new version is installed only after you accept it, unless you turned on automatic installation. If a recording is running when an update is ready, Transcriber waits until the recording ends before restarting to install it.",
                    comment: "Help article \"Updates and Licenses\", paragraph about installing an update.")),
            .paragraph(
                String(
                    localized: "help.updates.network",
                    defaultValue: "The check reads the list of versions on charlie404.github.io, and the update itself comes from github.com. The request carries no identifier, only the versions of Transcriber and Sparkle.",
                    comment: "Help article \"Updates and Licenses\", paragraph about what an update check sends. Host names and Sparkle (the update framework) stay as they are.")),
            .heading(
                String(
                    localized: "help.updates.heading.licenses", defaultValue: "Notices and licenses",
                    comment: "Help article \"Updates and Licenses\", heading of the section about third-party licenses.")),
            .paragraph(
                String(
                    localized: "help.updates.licenses",
                    defaultValue: "Help ▸ Notices and Licenses lists the components included in Transcriber, such as the speech models, FFmpeg, GRDB and Sparkle, with the full text of each license.",
                    comment: "Help article \"Updates and Licenses\", paragraph about the Notices and Licenses window. Component names stay as they are.")),
        ])

    static let shortcuts = Article(
        id: "shortcuts",
        chapter: .advanced,
        symbol: "keyboard",
        title: String(
            localized: "help.keys.title", defaultValue: "Keyboard Shortcuts",
            comment: "Help article title: the list of keyboard shortcuts."),
        summary: String(
            localized: "help.keys.summary",
            defaultValue: "Everything worth doing without letting go of the keyboard.",
            comment: "Help article one-line summary for the keyboard shortcuts article."),
        blocks: [
            .shortcuts([
                Shortcut(
                    keys: "⌘O",
                    action: String(
                        localized: "help.keys.import", defaultValue: "Import files",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⌘O.")),
                Shortcut(
                    keys: "⇧⌘O",
                    action: String(
                        localized: "help.keys.importFolder", defaultValue: "Import a folder",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⇧⌘O.")),
                Shortcut(
                    keys: "⌘R",
                    action: String(
                        localized: "help.keys.transcribe.v2",
                        defaultValue: "Transcribe or reprocess the open file",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⌘R: transcribes the file shown in the front window, or reprocesses it when it already has a transcript.")),
                Shortcut(
                    keys: "⇧⌘N",
                    action: String(
                        localized: "help.keys.record.v2", defaultValue: "Open the Record screen",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⇧⌘N. \"Record\" is the sidebar item that opens the recording screen.")),
                Shortcut(
                    keys: "⌫",
                    action: String(
                        localized: "help.keys.delete",
                        defaultValue: "Delete the selected files (⌦ works too)",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by the Delete key in the library list. ⌫ is Delete, ⌦ is Forward Delete; keep both symbols.")),
                Shortcut(
                    keys: "⌘,",
                    action: String(
                        localized: "help.keys.settings", defaultValue: "Open Settings",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Comma.")),
                Shortcut(
                    keys: "⌘?",
                    action: String(
                        localized: "help.keys.help", defaultValue: "Open Transcriber Help",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Question Mark. \"Transcriber Help\" is the Help menu item and window name.")),
            ]),
            .heading(
                String(
                    localized: "help.keys.heading.playback", defaultValue: "While listening",
                    comment: "Help article \"Keyboard Shortcuts\", heading of the playback shortcuts group.")),
            .shortcuts([
                Shortcut(
                    keys: "␣",
                    action: String(
                        localized: "help.keys.play", defaultValue: "Play or pause",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by the space bar.")),
                Shortcut(
                    keys: "⌥⌘←",
                    action: String(
                        localized: "help.keys.back", defaultValue: "Back 3 seconds",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Option Command Left Arrow.")),
                Shortcut(
                    keys: "⌥⌘→",
                    action: String(
                        localized: "help.keys.forward", defaultValue: "Forward 3 seconds",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Option Command Right Arrow.")),
                Shortcut(
                    keys: "⇧⌘]",
                    action: String(
                        localized: "help.keys.faster", defaultValue: "Speed up",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Shift Command Right Bracket.")),
                Shortcut(
                    keys: "⇧⌘[",
                    action: String(
                        localized: "help.keys.slower", defaultValue: "Slow down",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Shift Command Left Bracket.")),
            ]),
            .heading(
                String(
                    localized: "help.keys.heading.editing", defaultValue: "While correcting",
                    comment: "Help article \"Keyboard Shortcuts\", heading of the editing shortcuts group.")),
            .shortcuts([
                Shortcut(
                    keys: "⌥⌘F",
                    action: String(
                        localized: "help.keys.find", defaultValue: "Find and replace",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Option Command F.")),
                Shortcut(
                    keys: "⇧⌘B",
                    action: String(
                        localized: "help.keys.bookmark", defaultValue: "Bookmark at the playhead",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Shift Command B.")),
                Shortcut(
                    keys: "↩",
                    action: String(
                        localized: "help.keys.edit",
                        defaultValue: "Edit the passage that has the keyboard focus",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Return on a passage of the transcript reached with Tab.")),
                Shortcut(
                    keys: "⌘↩",
                    action: String(
                        localized: "help.keys.save", defaultValue: "Save the passage being edited",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Return while editing a passage.")),
                Shortcut(
                    keys: "⎋",
                    action: String(
                        localized: "help.keys.cancelEdit", defaultValue: "Cancel the edit",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Escape while editing a passage.")),
                Shortcut(
                    keys: "⌘Z",
                    action: String(
                        localized: "help.keys.undo", defaultValue: "Undo the last correction",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Z.")),
                Shortcut(
                    keys: "⇧⌘Z",
                    action: String(
                        localized: "help.keys.redo", defaultValue: "Redo the last undone correction",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Shift Command Z.")),
            ]),
        ])

    static let troubleshooting = Article(
        id: "troubleshooting",
        chapter: .advanced,
        symbol: "wrench.and.screwdriver",
        title: String(
            localized: "help.trouble.title", defaultValue: "If Something Goes Wrong",
            comment: "Help article title: troubleshooting the most common problems."),
        summary: String(
            localized: "help.trouble.summary.v2",
            defaultValue: "Silent recordings, a refused file, stopped processing, a library that will not open, and how to report a problem.",
            comment: "Help article one-line summary for the troubleshooting article."),
        blocks: [
            .heading(
                String(
                    localized: "help.trouble.heading.silent", defaultValue: "The recording is silent",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about silent recordings.")),
            .paragraph(
                String(
                    localized: "help.trouble.silent",
                    defaultValue: "The recording screen shows the state of both permissions and warns after five seconds if a source delivers nothing. Check System Settings ▸ Privacy & Security ▸ Microphone, and remember that screen recording permission, used for the sound of your apps, only takes effect the next time Transcriber starts.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about permissions when a recording is silent. \"System Settings ▸ Privacy & Security ▸ Microphone\" is the macOS path, use the official local wording.")),
            .heading(
                String(
                    localized: "help.trouble.heading.format", defaultValue: "A file is refused",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about unsupported files.")),
            .paragraph(
                String(
                    localized: "help.trouble.format.v2",
                    defaultValue: "MKV, WebM, AVI, WMV, FLV, OGG/Opus and WMA are read by FFmpeg, which comes with Transcriber. A file with no audio track is refused whatever the format. When files are refused, the alert gives the reason for each one.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about refused files. Format names and FFmpeg stay as they are.")),
            .heading(
                String(
                    localized: "help.trouble.heading.stopped", defaultValue: "Processing stopped",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about interrupted processing.")),
            .paragraph(
                String(
                    localized: "help.trouble.stopped.v2",
                    defaultValue: "Every step writes a resume point. If Transcriber is quit or crashes in the middle of a file, the next launch offers to resume every file that was interrupted, instead of starting over. Quitting while files are being transcribed asks for confirmation first. A failed file shows its reason in the library and in the Queue, where Copy Error Message copies it; Try Again in its pane runs it again. When a model is missing, the failure offers Open Settings, and Settings ▸ Models downloads it.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about resuming after an interruption and about failed files. \"Copy Error Message\", \"Try Again\" and \"Open Settings\" are command names.")),
            .heading(
                String(
                    localized: "help.trouble.heading.library", defaultValue: "The library does not open",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about a library that cannot be opened at launch.")),
            .paragraph(
                String(
                    localized: "help.trouble.library",
                    defaultValue: "If the library cannot be opened at launch, Transcriber shows the cause and what you can do: show the folder in the Finder, use the default location, choose another location or try again. Nothing is deleted.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about the screen shown when the library cannot be opened.")),
            .heading(
                String(
                    localized: "help.trouble.heading.quality", defaultValue: "The text is wrong",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about poor transcription quality.")),
            .bullets([
                String(
                    localized: "help.trouble.quality.language.v2",
                    defaultValue: "Set the language rather than leaving it to detection, then choose Transcribe Again in the library, or Reprocess in the file's pane. If the transcript carries your corrections, they are listed and you are asked first, and the current version is kept so you can restore it.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: set the language, then transcribe again. \"Transcribe Again\" and \"Reprocess\" are command names."),
                String(
                    localized: "help.trouble.quality.audio",
                    defaultValue: "On a noisy or uneven recording, level the loudness and reduce the noise before transcribing.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: enhance the audio first."),
                String(
                    localized: "help.trouble.quality.model",
                    defaultValue: "Compare Two Models runs a second model on the same audio so you can see which one reads it better.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: compare two models."),
                String(
                    localized: "help.trouble.quality.next",
                    defaultValue: "A change of Settings ▸ General ▸ Default Model or Compute Units applies from the next file, even in the middle of a batch, without restarting; the file being transcribed keeps the model it started with.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: when a change of model or compute units takes effect. \"Default Model\" and \"Compute Units\" are setting names."),
                String(
                    localized: "help.trouble.quality.lexicon.v2",
                    defaultValue: "Add the proper nouns and jargon of your field to Settings ▸ Text ▸ Custom Vocabulary. A word very close to one of them is replaced by it, but never a word that the macOS spelling checker knows in the language of the transcript.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: add words to the custom vocabulary, and what it never replaces."),
            ]),
            .heading(
                String(
                    localized: "help.trouble.heading.report", defaultValue: "Reporting a problem",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about reporting a problem to the author.")),
            .paragraph(
                String(
                    localized: "help.trouble.report",
                    defaultValue: "Help ▸ Report a Problem opens a new report on GitHub in your browser, filled in with the versions of Transcriber and macOS. Nothing is sent until you submit it there, which requires a GitHub account.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about the problem report form. GitHub is a name.")),
            .paragraph(
                String(
                    localized: "help.trouble.log",
                    defaultValue: "A diagnostic log helps to understand the problem: choose Help ▸ Export Diagnostic Log, then attach the file to the report. It holds the versions, the chip and memory of your Mac, the settings that help a diagnosis, the messages Transcriber recorded during this session and its most recent crash report. It contains no transcript, and the paths in your home folder start with ~.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about what the diagnostic log contains. Keep the ~ character as it is.")),
        ])
}
