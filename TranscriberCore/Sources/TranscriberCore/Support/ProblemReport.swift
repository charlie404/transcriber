import Foundation
import OSLog

/// Signalement d'un problème : formulaire prérempli, ouvert dans le navigateur.
///
/// Rien ne part de l'application. Le navigateur affiche le formulaire, l'utilisateur relit ce
/// qu'il contient et décide de l'envoyer ou non. Aucune adresse n'est écrite ici : le
/// formulaire appartient à l'application, qui le passe en paramètre.
public enum ProblemReport {

    /// Ce que l'auteur a besoin de savoir pour reproduire un défaut, et rien de plus.
    public struct SystemSummary: Sendable, Hashable {
        public var appVersion: String
        public var build: String
        public var operatingSystem: String
        public var chip: String
        public var memory: String
        public var interfaceLanguage: String
        public var systemLanguages: [String]

        public init(
            appVersion: String, build: String, operatingSystem: String, chip: String,
            memory: String, interfaceLanguage: String, systemLanguages: [String]
        ) {
            self.appVersion = appVersion
            self.build = build
            self.operatingSystem = operatingSystem
            self.chip = chip
            self.memory = memory
            self.interfaceLanguage = interfaceLanguage
            self.systemLanguages = systemLanguages
        }

        public static func current(bundle: Bundle = .main) -> SystemSummary {
            let info = bundle.infoDictionary ?? [:]
            let gigabytes = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
            return SystemSummary(
                appVersion: info["CFBundleShortVersionString"] as? String ?? "?",
                build: info["CFBundleVersion"] as? String ?? "?",
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                chip: ProblemReport.sysctlString("machdep.cpu.brand_string")
                    ?? ProblemReport.sysctlString("hw.model") ?? "?",
                memory: "\(Int(gigabytes.rounded())) GB",
                interfaceLanguage: bundle.preferredLocalizations.first ?? "?",
                systemLanguages: Array(Locale.preferredLanguages.prefix(3)))
        }

        /// Lignes en anglais : elles s'adressent à l'auteur, quelle que soit la langue de
        /// celui qui signale, comme la ligne de commande.
        public var lines: [String] {
            [
                "Transcriber \(appVersion) (\(build))",
                "macOS: \(operatingSystem)",
                "Chip: \(chip)",
                "Memory: \(memory)",
                "Interface language: \(interfaceLanguage)",
                "System languages: \(systemLanguages.joined(separator: ", "))",
            ]
        }
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// Titre prérempli : la version, que l'utilisateur complète.
    public static func issueTitle(summary: SystemSummary) -> String {
        "Transcriber \(summary.appVersion) (\(summary.build)): "
    }

    /// Corps prérempli : les questions, dans la langue de l'utilisateur, puis la
    /// configuration, en liste pour que GitHub garde une ligne par valeur.
    public static func issueBody(questions: [String], summary: SystemSummary) -> String {
        var parts = questions.map { "### \($0)\n\n\n" }
        parts.append("### System\n\n" + summary.lines.map { "- \($0)" }.joined(separator: "\n"))
        return parts.joined(separator: "\n") + "\n"
    }

    /// Adresse du formulaire avec titre et corps.
    ///
    /// `URLComponents` laisse « + » tel quel dans une requête, et un serveur qui lit le
    /// formulaire le prend pour une espace : « C++ » devenait « C  ». Le signe est donc
    /// encodé, comme « & », « = » et « # ».
    public static func issueURL(base: URL, title: String, body: String) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        components.percentEncodedQueryItems = [("title", title), ("body", body)].map {
            URLQueryItem(name: $0, value: $1.addingPercentEncoding(withAllowedCharacters: allowed))
        }
        return components.url
    }
}

/// Journal de diagnostic que l'utilisateur enregistre lui-même et joint à un signalement.
///
/// Il ne contient aucune transcription : la version, la configuration, les entrées du journal
/// de cette session émises par l'application et par ses moteurs, et le dernier rapport de
/// plantage que macOS a gardé pour Transcriber. Les chemins du dossier personnel commencent
/// par « ~ » : le nom du compte n'a rien à faire dans un signalement public.
public enum DiagnosticLog {

    public struct Entry: Sendable, Hashable {
        public let date: Date
        public let subsystem: String
        public let category: String
        public let level: String
        public let message: String

        public init(date: Date, subsystem: String, category: String, level: String, message: String) {
            self.date = date
            self.subsystem = subsystem
            self.category = category
            self.level = level
            self.message = message
        }
    }

    public struct Section: Sendable, Hashable {
        public let title: String
        public let lines: [String]

        public init(title: String, lines: [String]) {
            self.title = title
            self.lines = lines
        }
    }

    /// Sous-système des journaux de l'application.
    public static let applicationSubsystem = Workspace.bundleIdentifier

    /// Sous-systèmes retenus : l'application, et FluidAudio, qui journalise le chargement des
    /// modèles et ses échecs sous « FluidAudio » et « com.fluidaudio.* ». Le reste du
    /// processus (cadriciels du système) n'aide pas à comprendre un défaut de Transcriber.
    public static func isRelevant(subsystem: String) -> Bool {
        subsystem == applicationSubsystem || subsystem.hasPrefix(applicationSubsystem + ".")
            || subsystem == "FluidAudio" || subsystem.hasPrefix("com.fluidaudio")
    }

    /// Texte dont le dossier personnel est remplacé par « ~ ».
    ///
    /// Seul le dossier lui-même est remplacé : `/Users/marie` ne doit pas mordre sur
    /// `/Users/marie2`, qui ferait croire à un chemin que personne n'a écrit.
    public static func redacted(_ text: String, home: String) -> String {
        let trimmed = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard trimmed.count > 1,
            let expression = try? NSRegularExpression(
                pattern: NSRegularExpression.escapedPattern(for: trimmed) + "(?![A-Za-z0-9._-])")
        else { return text }
        return expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "~")
    }

    /// Entrées de cette session, depuis `since`, des sous-systèmes retenus.
    ///
    /// Le journal du système entier n'est lisible qu'avec un droit réservé : celui du
    /// processus en cours l'est toujours, et c'est lui qui a vu le défaut.
    public static func readEntries(since: Date, limit: Int = 2000) throws -> [Entry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = store.position(date: since)
        let predicate = NSPredicate(
            format: "subsystem == %@ OR subsystem BEGINSWITH %@ OR subsystem BEGINSWITH %@",
            applicationSubsystem, "com.fluidaudio", "FluidAudio")
        var entries: [Entry] = []
        for case let log as OSLogEntryLog in try store.getEntries(at: position, matching: predicate)
        {
            guard isRelevant(subsystem: log.subsystem) else { continue }
            entries.append(
                Entry(
                    date: log.date, subsystem: log.subsystem, category: log.category,
                    level: levelName(log.level), message: log.composedMessage))
        }
        return Array(entries.suffix(limit))
    }

    static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        case .undefined: return "default"
        @unknown default: return "default"
        }
    }

    /// Dossier où macOS range les rapports de plantage de l'utilisateur.
    public static var crashReportsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    }

    /// Rapports de plantage de Transcriber (application ou ligne de commande) postérieurs à
    /// `since`, du plus récent au plus ancien.
    public static func recentCrashReports(in directory: URL = crashReportsDirectory, since: Date)
        -> [URL]
    {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles])
        else { return [] }
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
        }
        return
            urls
            .filter { url in
                let name = url.lastPathComponent.lowercased()
                return ["ips", "crash"].contains(url.pathExtension.lowercased())
                    && (name.hasPrefix("transcriber-") || name.hasPrefix("transcriber_"))
                    && date(url) >= since
            }
            .sorted { date($0) > date($1) }
    }

    /// Texte du journal.
    public static func render(
        summary: ProblemReport.SystemSummary, sections: [Section], entries: [Entry],
        crashReport: (name: String, text: String)?, home: String, generatedAt: Date = Date()
    ) -> String {
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines = [
            "Transcriber diagnostic log",
            "Generated: \(timestamp.string(from: generatedAt))",
            "No transcript is included. Paths inside the home folder start with ~.",
            "",
        ]
        lines += summary.lines
        for section in sections {
            lines += ["", "## \(section.title)"]
            lines += section.lines.isEmpty ? ["(none)"] : section.lines
        }
        lines += ["", "## Log of this session (\(entries.count) entries)"]
        if entries.isEmpty { lines.append("(none)") }
        for entry in entries {
            lines.append(
                "\(timestamp.string(from: entry.date)) [\(entry.level)] "
                    + "\(entry.subsystem)/\(entry.category): \(entry.message)")
        }
        if let crashReport {
            lines += ["", "## Most recent crash report: \(crashReport.name)", crashReport.text]
        }
        return redacted(lines.joined(separator: "\n") + "\n", home: home)
    }
}
