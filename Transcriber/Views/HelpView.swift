import SwiftUI

/// Fenêtre d'aide : sommaire à gauche, article à droite, recherche en haut.
///
/// Une aide séparée plutôt qu'un livret Apple Help : le contenu vit dans le même catalogue
/// de chaînes que le reste de l'interface, il suit donc la langue choisie dans les réglages
/// sans avoir à maintenir neuf bundles `.help` indexés à part.
struct HelpView: View {

    @State private var selection: String? = HelpContent.all.first?.id
    @State private var query = ""

    private var matches: [HelpContent.Article] {
        HelpContent.articles(matching: query)
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 260, max: 320)
        } detail: {
            if let selection, let article = HelpContent.article(id: selection) {
                HelpArticleView(article: article)
            } else {
                ContentUnavailableView(
                    "No Article Selected", systemImage: "questionmark.circle",
                    description: Text("Choose a topic on the left."))
            }
        }
        .navigationTitle("Transcriber Help")
        .frame(minWidth: 720, minHeight: 520)
    }

    @ViewBuilder
    private var sidebar: some View {
        List(selection: $selection) {
            if query.isEmpty {
                ForEach(HelpContent.Chapter.allCases) { chapter in
                    Section(chapter.title) {
                        ForEach(HelpContent.articles(in: chapter)) { row($0) }
                    }
                }
            } else if matches.isEmpty {
                // Pas de ContentUnavailableView ici : la liste garde son champ de recherche
                // au-dessus, et le remplacer ferait disparaître ce que l'on est en train de taper.
                Text("No result.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(matches) { row($0) }
            }
        }
        .listStyle(.sidebar)
        .searchable(
            text: $query, placement: .sidebar,
            prompt: Text("Search the help"))
        .onChange(of: query) { _, _ in
            // Une sélection restée sur un article filtré laisserait le détail sans rapport
            // avec ce que montre la liste.
            if let selection, !matches.contains(where: { $0.id == selection }) {
                self.selection = matches.first?.id
            }
        }
    }

    private func row(_ article: HelpContent.Article) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(article.title)
                Text(article.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        } icon: {
            Image(systemName: article.symbol)
        }
        .padding(.vertical, 2)
        .tag(article.id)
    }
}

/// Rendu d'un article : les blocs sont typés, chacun a sa mise en forme.
struct HelpArticleView: View {

    let article: HelpContent.Article

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(article.title, systemImage: article.symbol)
                        .font(.title2.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                    Text(article.summary)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                ForEach(article.blocks) { block in
                    view(for: block)
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Repartir du haut à chaque article : garder le défilement précédent donnerait
        // l'impression d'ouvrir un article déjà lu à moitié.
        .id(article.id)
    }

    @ViewBuilder
    private func view(for block: HelpContent.Block) -> some View {
        switch block {
        case .heading(let text):
            Text(text)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

        case .paragraph(let text):
            Text(text)
                .fixedSize(horizontal: false, vertical: true)

        case .steps(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(index + 1, format: .number)
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Color.accentColor, in: Circle())
                        Text(item)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .bullets(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .frame(width: 5, height: 5)
                            .foregroundStyle(.secondary)
                        Text(item)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .tip(let text):
            callout(text, symbol: "lightbulb", tint: .accentColor)

        case .caution(let text):
            callout(text, symbol: "exclamationmark.triangle", tint: .orange)

        case .shortcuts(let items):
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, shortcut in
                    if index > 0 { Divider() }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(shortcut.action)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: shortcut.keys)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .padding(.vertical, 7)
                }
            }
            .padding(.horizontal, 12)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func callout(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.large)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.25)))
    }
}
