import AppKit
import SwiftUI

/// Identifiant de la fenêtre des mentions, partagé par la scène et par le menu Aide.
enum LicensesWindow {
    static let id = "licenses"
}

/// Aide ▸ Mentions et licences : les textes de `Contents/Resources/Licenses` et `Credits.rtf`.
///
/// Les licences MIT, BSD, zlib et Apache demandent que leur texte accompagne le binaire, et la
/// LGPL de FFmpeg que l'on puisse lire la licence et trouver les sources. Les fichiers étaient
/// dans le bundle, mais aucun écran ne les montrait. Le panneau « À propos » renvoie à ce menu.
struct LicensesView: View {

    struct Notice: Identifiable, Hashable {
        let id: String
        let title: String
        let url: URL
        let isRichText: Bool
    }

    @State private var notices: [Notice] = []
    @State private var selection: Notice.ID?

    var body: some View {
        HStack(spacing: 0) {
            List(notices, selection: $selection) { notice in
                Text(verbatim: notice.title).tag(notice.id)
            }
            .frame(width: 230)

            Divider()

            ZStack {
                NoticeTextView(notice: notices.first { $0.id == selection })
                if notices.isEmpty {
                    ContentUnavailableView(
                        "No License Files", systemImage: "doc.text",
                        description: Text("This copy of Transcriber contains no license texts."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 460)
        .task {
            notices = Self.bundledNotices()
            if selection == nil { selection = notices.first?.id }
        }
    }

    /// `Credits.rtf` d'abord, sous le nom de l'application, puis une entrée par composant.
    static func bundledNotices(bundle: Bundle = .main) -> [Notice] {
        var notices: [Notice] = []
        if let credits = bundle.url(forResource: "Credits", withExtension: "rtf") {
            notices.append(
                Notice(id: "credits", title: "Transcriber", url: credits, isRichText: true))
        }
        let files =
            (bundle.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? [])
            .sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                    == .orderedAscending
            }
        notices += files.map {
            Notice(
                id: $0.lastPathComponent, title: $0.deletingPathExtension().lastPathComponent,
                url: $0, isRichText: false)
        }
        return notices
    }
}

/// Texte d'une mention, en lecture seule et sélectionnable.
///
/// Une vue AppKit plutôt qu'un `Text` : certains fichiers dépassent cinquante kilo-octets, et
/// leur mise en forme en colonnes demande une police à chasse fixe et un défilement qui ne
/// recalcule pas toute la vue.
private struct NoticeTextView: NSViewRepresentable {
    let notice: LicensesView.Notice?

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = true
            textView.backgroundColor = .textBackgroundColor
            textView.textContainerInset = NSSize(width: 16, height: 14)
            textView.isAutomaticLinkDetectionEnabled = true
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
            context.coordinator.shownId != notice?.id
        else { return }
        context.coordinator.shownId = notice?.id
        textView.textStorage?.setAttributedString(Self.content(of: notice))
        textView.scrollToBeginningOfDocument(nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shownId: String?
    }

    static func content(of notice: LicensesView.Notice?) -> NSAttributedString {
        guard let notice else { return NSAttributedString() }
        if notice.isRichText,
            let rich = try? NSMutableAttributedString(
                url: notice.url,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil)
        {
            return adaptedToAppearance(rich)
        }
        let text = (try? String(contentsOf: notice.url, encoding: .utf8)) ?? ""
        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.textColor,
            ])
    }

    /// Un RTF sans couleur s'affiche en noir, illisible en apparence sombre : la couleur du
    /// texte du système prend la place de l'absence de couleur.
    static func adaptedToAppearance(_ text: NSMutableAttributedString) -> NSAttributedString {
        let range = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.foregroundColor, in: range) { value, subrange, _ in
            if value == nil { text.addAttribute(.foregroundColor, value: NSColor.textColor, range: subrange) }
        }
        return text
    }
}

/// Panneau « À propos » qui dit aussi la configuration requise et où trouver les mises à
/// jour.
///
/// Le panneau standard n'affichait que `Credits.rtf` : ni site, ni contact, ni ce que
/// l'application demande au Mac. Le texte ajouté passe avant les mentions, dans la langue de
/// l'interface.
@MainActor
enum AboutPanel {

    static let releasesURL = URL(string: "https://github.com/charlie404/transcriber-releases")!

    static func show() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.paragraphSpacing = 6
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: centered,
        ]

        let credits = NSMutableAttributedString()
        credits.append(
            NSAttributedString(
                string: String(
                    localized:
                        "Requires a Mac with Apple silicon and macOS 14 or later. Summaries, meeting notes and questions with the macOS model require macOS 26 with Apple Intelligence."
                ) + "\n",
                attributes: body))
        credits.append(
            NSAttributedString(
                string: String(localized: "Updates and problem reports:") + " ", attributes: body))
        var link = body
        link[.link] = releasesURL
        credits.append(
            NSAttributedString(string: "github.com/charlie404/transcriber-releases", attributes: link))
        credits.append(
            NSAttributedString(
                string: "\n" + String(localized: "License texts: Help ▸ Notices and Licenses.") + "\n\n",
                attributes: body))

        if let url = Bundle.main.url(forResource: "Credits", withExtension: "rtf"),
            let rich = try? NSMutableAttributedString(
                url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil)
        {
            credits.append(NoticeTextView.adaptedToAppearance(rich))
        }

        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }
}
