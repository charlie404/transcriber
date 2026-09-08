import Foundation

/// Contenu de la rubrique d'aide.
///
/// Les articles sont décrits en données plutôt qu'en vues : la recherche a besoin du texte
/// brut, et une vue SwiftUI ne se laisse pas interroger. Chaque chaîne passe par
/// `String(localized:)` avec un commentaire, comme le reste de l'interface ; le catalogue
/// `Localizable.xcstrings` reste l'unique surface de traduction de l'application.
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
        automation, privacy, shortcuts, troubleshooting,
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
                    localized: "help.start.intro",
                    defaultValue: "Transcriber turns a recording into a transcript where every sentence is timed and attributed to a speaker. Nothing is sent anywhere: the models run on your Mac, and they keep working with the Wi-Fi turned off.",
                    comment: "Help article \"Getting Started\", opening paragraph explaining what the app does.")),
            .heading(
                String(
                    localized: "help.start.heading.models", defaultValue: "Download the models",
                    comment: "Help article \"Getting Started\", heading of the section about downloading the machine-learning models.")),
            .paragraph(
                String(
                    localized: "help.start.models",
                    defaultValue: "Transcriber ships without its models so that you choose what lands on your disk. Open Settings ▸ Models and download at least a transcription model and the diarization model. This is the only step that needs a network connection, and you only do it once.",
                    comment: "Help article \"Getting Started\", paragraph telling the user to download models from the Models settings pane. \"diarization\" is the process of telling speakers apart.")),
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
                    localized: "help.start.step.wait",
                    defaultValue: "Processing starts on its own. The Queue shows the current step and the time left.",
                    comment: "Help article \"Getting Started\", second step: the file is processed automatically."),
                String(
                    localized: "help.start.step.open",
                    defaultValue: "Click the file in the library to read the transcript, play it back and correct the speakers.",
                    comment: "Help article \"Getting Started\", third step: opening the finished transcript."),
            ]),
            .tip(
                String(
                    localized: "help.start.tip.language",
                    defaultValue: "If you know the language of a long recording, set it in Settings ▸ General before importing. A multilingual model that guesses wrong tends to stay wrong for several minutes.",
                    comment: "Help article \"Getting Started\", tip box about setting the transcription language ahead of time.")),
            .paragraph(
                String(
                    localized: "help.start.speed",
                    defaultValue: "Expect roughly one minute of processing per hour of audio on an Apple silicon Mac. The first run of a model is slower, because macOS compiles it for your machine.",
                    comment: "Help article \"Getting Started\", paragraph setting expectations about processing speed.")),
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
                    localized: "help.import.drag",
                    defaultValue: "Drag files or folders onto the library, or onto the app icon in the Dock.",
                    comment: "Help article \"Bringing Files In\", bullet: drag and drop."),
                String(
                    localized: "help.import.menu",
                    defaultValue: "File ▸ Import Files (⌘O) and File ▸ Import Folder (⇧⌘O). A folder is explored down to its last subfolder.",
                    comment: "Help article \"Bringing Files In\", bullet: the File menu commands. Keep the keyboard shortcuts as they are."),
                String(
                    localized: "help.import.watch",
                    defaultValue: "Settings ▸ General ▸ Folder Watching picks up every new file dropped into a folder of your choice.",
                    comment: "Help article \"Bringing Files In\", bullet: the watched folder feature."),
                String(
                    localized: "help.import.url",
                    defaultValue: "Processing ▸ Import from a URL fetches the audio of an online address. It needs yt-dlp installed on your Mac.",
                    comment: "Help article \"Bringing Files In\", bullet: importing from a web address. yt-dlp is a program name, keep it."),
                String(
                    localized: "help.import.finder",
                    defaultValue: "In the Finder, right-click a file and choose Services ▸ Transcribe with Transcriber.",
                    comment: "Help article \"Bringing Files In\", bullet: the macOS Services menu entry."),
                String(
                    localized: "help.import.shortcuts",
                    defaultValue: "The Shortcuts app can transcribe a file, read a transcript back and export it.",
                    comment: "Help article \"Bringing Files In\", bullet: the Shortcuts app actions. \"Shortcuts\" is the Apple app name."),
            ]),
            .heading(
                String(
                    localized: "help.import.heading.formats", defaultValue: "Supported formats",
                    comment: "Help article \"Bringing Files In\", heading of the section listing the supported file formats.")),
            .paragraph(
                String(
                    localized: "help.import.formats",
                    defaultValue: "MP3, WAV, M4A, AAC, FLAC, AIFF, CAF, MP4, MOV and M4V open directly. MKV, WebM, AVI, WMV, FLV, OGG/Opus and WMA go through FFmpeg, which must be installed separately.",
                    comment: "Help article \"Bringing Files In\", paragraph listing supported media formats. Format names and FFmpeg stay as they are.")),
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
                    localized: "help.record.permission",
                    defaultValue: "The microphone is requested the first time you record. Capturing the sound of your apps uses screen recording permission, which macOS only applies at the next launch of Transcriber.",
                    comment: "Help article \"Recording\", warning box about the two system permissions needed.")),
            .heading(
                String(
                    localized: "help.record.heading.discreet", defaultValue: "Without a window",
                    comment: "Help article \"Recording\", heading of the section about the menu bar item.")),
            .paragraph(
                String(
                    localized: "help.record.menubar",
                    defaultValue: "The Transcriber icon in the menu bar starts and stops a recording without bringing the window forward. Settings ▸ Automation can also start recording on its own as soon as another app takes the microphone, which usually means a call has begun.",
                    comment: "Help article \"Recording\", paragraph about the menu bar extra and automatic start.")),
            .tip(
                String(
                    localized: "help.record.tip.device",
                    defaultValue: "If you unplug a headset mid-recording, capture resumes on the new device by itself. The recording is not cut.",
                    comment: "Help article \"Recording\", tip about changing audio device during a recording.")),
            .paragraph(
                String(
                    localized: "help.record.recovery",
                    defaultValue: "Your Mac stays awake while recording and while a transcript is being made, so a long job does not stop when the screen goes dark. Closing the lid still puts the Mac to sleep.",
                    comment: "Help article \"Recording\", paragraph about the Mac staying awake.")),
            .paragraph(
                String(
                    localized: "help.record.crash",
                    defaultValue: "If Transcriber quits or crashes while recording, the audio is not lost: it is already on disk, only the file header is wrong. The next launch repairs it and offers the recording. The last few seconds may be missing.",
                    comment: "Help article \"Recording\", paragraph about recovering an interrupted recording.")),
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
                    localized: "help.lang.ui",
                    defaultValue: "The interface follows your system language. Settings ▸ General ▸ Interface Language forces another one, which relaunches Transcriber.",
                    comment: "Help article \"Languages\", bullet about the interface language."),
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
                    localized: "help.lang.tip.set",
                    defaultValue: "Setting the language rather than leaving it to detection is the single most effective thing you can do for a long recording.",
                    comment: "Help article \"Languages\", tip encouraging the user to set the language explicitly.")),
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
                    localized: "help.speakers.rename",
                    defaultValue: "Double-click a name to rename a speaker everywhere in the file at once.",
                    comment: "Help article \"Speakers\", bullet about renaming."),
                String(
                    localized: "help.speakers.merge",
                    defaultValue: "Select two speakers and choose Merge when the same person was split in two.",
                    comment: "Help article \"Speakers\", bullet about merging two speakers."),
                String(
                    localized: "help.speakers.split",
                    defaultValue: "Select the wrong passages in the transcript, then Split to move them to a new speaker.",
                    comment: "Help article \"Speakers\", bullet about splitting one speaker into two."),
                String(
                    localized: "help.speakers.assign",
                    defaultValue: "Select passages and a speaker, then Assign to hand those passages over.",
                    comment: "Help article \"Speakers\", bullet about reassigning segments to another speaker."),
            ]),
            .paragraph(
                String(
                    localized: "help.speakers.undo",
                    defaultValue: "Every one of these corrections can be undone with ⌘Z, including a merge.",
                    comment: "Help article \"Speakers\", paragraph about undo. ⌘Z is the standard undo shortcut.")),
            .heading(
                String(
                    localized: "help.speakers.heading.library", defaultValue: "Recognising a voice again",
                    comment: "Help article \"Speakers\", heading of the section about the voice library.")),
            .paragraph(
                String(
                    localized: "help.speakers.library",
                    defaultValue: "Right-click a speaker and choose Identify as a Known Person to store their voiceprint. In your next files, that person is named on their own. People lists everyone Transcriber has learned, and lets you erase the whole library in one action.",
                    comment: "Help article \"Speakers\", paragraph about enrolling a voice into the voice library.")),
            .heading(
                String(
                    localized: "help.speakers.heading.tuning", defaultValue: "When the count is wrong",
                    comment: "Help article \"Speakers\", heading of the section about tuning diarization settings.")),
            .paragraph(
                String(
                    localized: "help.speakers.tuning",
                    defaultValue: "If too many or too few speakers were found, use Diarization above the transcript: state the expected number of speakers, or move the grouping threshold, then run the analysis again. Only the speakers are recomputed, the text is left alone.",
                    comment: "Help article \"Speakers\", paragraph about the diarization settings sheet.")),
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
                    localized: "help.edit.playback",
                    defaultValue: "Playback follows the text word by word. Click anywhere in the transcript to jump there, and use the speed control from 0.5× to 3×. The pitch is corrected, so a voice stays natural at double speed.",
                    comment: "Help article \"Editing a Transcript\", paragraph about synchronised playback.")),
            .paragraph(
                String(
                    localized: "help.edit.text",
                    defaultValue: "Edit the text straight in place. Timings are kept, so a corrected transcript still lines up with the audio and still exports as subtitles.",
                    comment: "Help article \"Editing a Transcript\", paragraph about editing the text itself.")),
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
                    localized: "help.edit.review",
                    defaultValue: "Review mode walks only through the passages the model was unsure about, instead of the whole file.",
                    comment: "Help article \"Editing a Transcript\", bullet about the review tab of the inspector."),
                String(
                    localized: "help.edit.pedal",
                    defaultValue: "A USB foot pedal can drive play, pause and rewind while you keep both hands on the keyboard.",
                    comment: "Help article \"Editing a Transcript\", bullet about USB foot pedal support."),
            ]),
            .paragraph(
                String(
                    localized: "help.edit.notes",
                    defaultValue: "The Notes tab of the inspector holds free-form notes about the recording: who called the meeting, what is left to check, a case number. They are saved as you type, they are searchable from the library, and they travel with the transcript into Markdown and JSON exports.",
                    comment: "Help article \"Editing a Transcript\", paragraph about the free-form notes tab.")),
            .tip(
                String(
                    localized: "help.edit.tip.uncertain",
                    defaultValue: "Turn on Settings ▸ General ▸ Flag Low-Confidence Words to see at a glance where the model hesitated.",
                    comment: "Help article \"Editing a Transcript\", tip about the uncertain-words setting.")),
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
                    localized: "help.search.fulltext",
                    defaultValue: "Search in the sidebar looks through every transcript at once and answers as you type. Filters narrow it down to a folder, a tag, a speaker, a language or a period.",
                    comment: "Help article \"Searching\", paragraph about full-text search.")),
            .heading(
                String(
                    localized: "help.search.heading.meaning", defaultValue: "Searching by meaning",
                    comment: "Help article \"Searching\", heading of the section about semantic search.")),
            .paragraph(
                String(
                    localized: "help.search.meaning",
                    defaultValue: "By Meaning finds a passage when you no longer remember the exact words: ask for “funding of the tramways” and it surfaces the moment it was discussed, whatever wording was used. Build the index once from the same panel; it stays on your Mac like everything else.",
                    comment: "Help article \"Searching\", paragraph about semantic search. The quoted example query can be adapted to something natural in the target language.")),
            .tip(
                String(
                    localized: "help.search.tip.index",
                    defaultValue: "Searching by meaning compares passages encoded by the same language model, so index a file again after you change its language.",
                    comment: "Help article \"Searching\", tip about re-indexing after a language change.")),
        ])

    static let analysis = Article(
        id: "analysis",
        chapter: .everyday,
        symbol: "wand.and.stars",
        title: String(
            localized: "help.analysis.title", defaultValue: "Summaries and Reports",
            comment: "Help article title: the local language-model features."),
        summary: String(
            localized: "help.analysis.summary",
            defaultValue: "Summarise, list the decisions, ask a question, with the model built into macOS.",
            comment: "Help article one-line summary for the article about local analysis."),
        blocks: [
            .paragraph(
                String(
                    localized: "help.analysis.intro",
                    defaultValue: "The Analysis tab of the inspector writes a summary, a report of the decisions, actions and open questions, a title and keywords, and answers a free question about the file. Everything goes through the language model of macOS, on your Mac.",
                    comment: "Help article \"Summaries and Reports\", opening paragraph.")),
            .paragraph(
                String(
                    localized: "help.analysis.language",
                    defaultValue: "The result comes out in the language of the transcript, and an answer in the language of your question, never in the language of the interface.",
                    comment: "Help article \"Summaries and Reports\", paragraph about which language the output uses.")),
            .paragraph(
                String(
                    localized: "help.analysis.persisted",
                    defaultValue: "A summary is kept with the recording: it comes back when you reopen the file, it can be edited in place, and it travels with the transcript into exports. Asking for a new one when you edited the old one asks for confirmation first.",
                    comment: "Help article \"Summaries and Reports\", paragraph about the summary being stored and editable.")),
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
                    localized: "help.analysis.external",
                    defaultValue: "An external service (Ollama, Claude, OpenAI) can be connected in Settings ▸ Analysis. It is off by default, and Transcriber always warns you before any text leaves your Mac.",
                    comment: "Help article \"Summaries and Reports\", warning box about the optional external service. Ollama, Claude and OpenAI are product names.")),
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
                    localized: "help.export.options",
                    defaultValue: "Before exporting you can drop the timecodes, drop the speaker names or remove the filler words. Removing fillers uses a list for the language of the transcript, not for the language of the interface.",
                    comment: "Help article \"Exporting\", paragraph about the export options.")),
            .paragraph(
                String(
                    localized: "help.export.templates",
                    defaultValue: "A template lets you set the exact shape of a text export once and reuse it. File ▸ Export Selection exports the recordings you selected; with nothing selected, it exports what the list currently shows.",
                    comment: "Help article \"Exporting\", paragraph about templates and batch export.")),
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
                    localized: "help.org.folders",
                    defaultValue: "Create folders in the sidebar and drag recordings into them; folders can be nested. Tags cut across folders: a file can carry several, and clicking one lists everything that carries it.",
                    comment: "Help article \"Organising Your Library\", paragraph about folders and tags.")),
            .paragraph(
                String(
                    localized: "help.org.selection",
                    defaultValue: "Shift-click or Command-click to take several files at once: the context menu, the buttons in the right-hand pane and the Delete key then apply to the whole selection. Dragging any file of a selection onto a folder files them all.",
                    comment: "Help article \"Organising Your Library\", paragraph about selecting several recordings and acting on them together.")),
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
                    localized: "help.org.space",
                    defaultValue: "The normalised audio of a file is what takes the room. More ▸ Delete Audio, Keep Text removes it and leaves the transcript, its speakers and its annotations untouched. Settings ▸ Privacy can do the same automatically past a chosen age.",
                    comment: "Help article \"Organising Your Library\", paragraph about deleting the audio while keeping the transcript.")),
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
                    localized: "help.auto.watch",
                    defaultValue: "A watched folder transcribes everything dropped into it, without opening the app.",
                    comment: "Help article \"Automation\", bullet about the watched folder."),
                String(
                    localized: "help.auto.script",
                    defaultValue: "A post-processing script runs at the end of each file, with the transcript as its input.",
                    comment: "Help article \"Automation\", bullet about the post-processing script."),
                String(
                    localized: "help.auto.shortcuts",
                    defaultValue: "The Shortcuts app can transcribe, read back and export, so Transcriber fits into a larger workflow.",
                    comment: "Help article \"Automation\", bullet about the Shortcuts app."),
                String(
                    localized: "help.auto.pedal",
                    defaultValue: "A USB foot pedal, set up in Settings ▸ Audio, drives play, pause and rewind.",
                    comment: "Help article \"Automation\", bullet about the foot pedal."),
            ]),
            .heading(
                String(
                    localized: "help.auto.heading.cli", defaultValue: "Command line and agents",
                    comment: "Help article \"Automation\", heading of the section about the CLI and the MCP server.")),
            .paragraph(
                String(
                    localized: "help.auto.cli",
                    defaultValue: "The same engine drives a command-line tool, transcriber, for batch work and for chaining with other programs. It also exposes your library to a local agent over its standard input and output, without ever opening a network socket. Both are in English and are not translated: they are meant for programs.",
                    comment: "Help article \"Automation\", paragraph about the CLI and MCP server. \"transcriber\" is the command name, keep it as it is.")),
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
                    localized: "help.privacy.offline",
                    defaultValue: "Once the models are downloaded, everything works in airplane mode.",
                    comment: "Help article \"Privacy and Your Data\", bullet about offline operation."),
                String(
                    localized: "help.privacy.telemetry",
                    defaultValue: "No account, no telemetry, no identifier of any kind is sent.",
                    comment: "Help article \"Privacy and Your Data\", bullet about the absence of telemetry."),
                String(
                    localized: "help.privacy.network",
                    defaultValue: "The network is used in four cases, all of them things you ask for: downloading a model, installing the yt-dlp downloader, fetching a media file whose address you paste, and the external analysis service if you turn it on yourself.",
                    comment: "Help article \"Privacy and Your Data\", bullet listing the four network uses."),
            ]),
            .paragraph(
                String(
                    localized: "help.privacy.disclosure",
                    defaultValue: "Settings ▸ Privacy lists every connection the app can open, the address it reaches, what triggers it and the setting that turns it off. The command “transcriber network” prints the same list.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about the outgoing connections table.")),
            .paragraph(
                String(
                    localized: "help.privacy.workspace",
                    defaultValue: "Transcripts, voiceprints and normalised audio all live in a single workspace folder, and nowhere else. Settings ▸ Privacy shows it, opens it and moves it. Your original files are never copied out of where you keep them.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about the workspace folder.")),
            .paragraph(
                String(
                    localized: "help.privacy.erase",
                    defaultValue: "People ▸ Erase All deletes every stored voiceprint in one action. Deleting a recording removes its audio, its transcript and its annotations for good.",
                    comment: "Help article \"Privacy and Your Data\", paragraph about erasing data.")),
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
                        localized: "help.keys.transcribe", defaultValue: "Start the transcription",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⌘R.")),
                Shortcut(
                    keys: "⇧⌘N",
                    action: String(
                        localized: "help.keys.record", defaultValue: "Record from the microphone",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by ⇧⌘N.")),
                Shortcut(
                    keys: "⌫",
                    action: String(
                        localized: "help.keys.delete",
                        defaultValue: "Delete the selected files (⌦ works too)",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by the Delete key in the library list. ⌫ is Delete, ⌦ is Forward Delete; keep both symbols.")),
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
                    keys: "⌘←",
                    action: String(
                        localized: "help.keys.back", defaultValue: "Back 3 seconds",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Left Arrow.")),
                Shortcut(
                    keys: "⌘→",
                    action: String(
                        localized: "help.keys.forward", defaultValue: "Forward 3 seconds",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Right Arrow.")),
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
                    keys: "⌘Z",
                    action: String(
                        localized: "help.keys.undo", defaultValue: "Undo the last correction",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Z.")),
                Shortcut(
                    keys: "⌘,",
                    action: String(
                        localized: "help.keys.settings", defaultValue: "Open Settings",
                        comment: "Help article \"Keyboard Shortcuts\", action performed by Command Comma.")),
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
            localized: "help.trouble.summary",
            defaultValue: "Silent recordings, a file that will not open, processing that stopped.",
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
                    localized: "help.trouble.format",
                    defaultValue: "MKV, WebM, AVI, WMV, FLV, OGG/Opus and WMA need FFmpeg. Install it, then import the file again. A file with no audio track is refused whatever the format.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about formats needing FFmpeg.")),
            .heading(
                String(
                    localized: "help.trouble.heading.stopped", defaultValue: "Processing stopped",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about interrupted processing.")),
            .paragraph(
                String(
                    localized: "help.trouble.stopped",
                    defaultValue: "Every step writes a resume point. If Transcriber is quit or crashes in the middle of a file, it offers to pick up where it left off instead of starting over. A failed file shows its reason in the library and can be run again with Reprocess.",
                    comment: "Help article \"If Something Goes Wrong\", paragraph about resuming after an interruption.")),
            .heading(
                String(
                    localized: "help.trouble.heading.quality", defaultValue: "The text is wrong",
                    comment: "Help article \"If Something Goes Wrong\", heading of the section about poor transcription quality.")),
            .bullets([
                String(
                    localized: "help.trouble.quality.language",
                    defaultValue: "Set the language rather than leaving it to detection, then transcribe again.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: set the language."),
                String(
                    localized: "help.trouble.quality.audio",
                    defaultValue: "On a noisy or uneven recording, level the loudness and reduce the noise before transcribing.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: enhance the audio first."),
                String(
                    localized: "help.trouble.quality.model",
                    defaultValue: "Compare Two Models runs a second model on the same audio so you can see which one reads it better.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: compare two models."),
                String(
                    localized: "help.trouble.quality.lexicon",
                    defaultValue: "Add the proper nouns and jargon of your field to the lexicon in Settings ▸ Text.",
                    comment: "Help article \"If Something Goes Wrong\", bullet: add words to the lexicon."),
            ]),
        ])
}
