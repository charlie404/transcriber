import Foundation

/// Ce que l'écran de recherche dit quand il n'a aucun résultat à montrer.
///
/// « Aucun passage ne correspond » s'affichait aussi pour une requête qui n'avait pas été
/// cherchée : une lettre seule, ou une recherche par le sens pas encore validée. L'utilisateur
/// concluait que le passage n'existait pas.
public enum SearchFeedback: Sendable, Equatable {
    /// Rien n'est saisi ni filtré.
    case invitation
    /// La requête est trop courte pour être cherchée et aucun filtre n'est posé.
    case needsMoreCharacters
    /// La requête attend d'être validée.
    case awaitingSubmission
    /// La recherche a eu lieu et n'a rien trouvé.
    case noMatch

    /// Recherche par mots-clés, lancée à la frappe : `searched` est la dernière requête
    /// réellement passée au moteur, sans les espaces de bord.
    public static func keywords(filters: SearchFilters, searched: String?) -> SearchFeedback {
        let trimmed = filters.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var criteria = filters
        criteria.query = ""
        let filtered = !criteria.isEmpty
        if trimmed.isEmpty, !filtered { return .invitation }
        if !trimmed.isEmpty, !SearchFilters.isSearchable(trimmed), !filtered {
            return .needsMoreCharacters
        }
        if trimmed != (searched ?? "") { return .awaitingSubmission }
        return .noMatch
    }

    /// Recherche par le sens, lancée à la validation : son vide s'explique ensuite par
    /// `SemanticIndex.Outcome.emptyReason`.
    public static func meaning(query: String, searched: String?) -> SearchFeedback {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .invitation }
        if trimmed != searched { return .awaitingSubmission }
        return .noMatch
    }
}

extension SemanticIndex {

    /// Score de chaque passage rapporté au meilleur de la liste, entre 0 et 1.
    ///
    /// La similarité brute n'est pas un pourcentage : une reformulation fidèle tourne autour
    /// de 0,3, et le maximum baisse avec la longueur du passage. Affichée en « 31 % », elle
    /// faisait croire à une correspondance médiocre pour le meilleur résultat possible.
    public static func relativeRelevance(of results: [Result]) -> [Int64: Double] {
        let best = results.map(\.similarity).max() ?? 0
        return results.reduce(into: [:]) { scores, result in
            scores[result.segmentId] =
                best > 0 ? min(1, max(0, Double(result.similarity / best))) : 0
        }
    }
}

/// Période proposée par le filtre de date de la recherche.
public enum SearchPeriod: String, CaseIterable, Identifiable, Sendable {
    case any, week, month, year, custom
    public var id: String { rawValue }
}

extension SearchFilters {

    /// Pose les bornes de la période, sur la date de prise de son.
    ///
    /// Les préréglages glissent depuis `now` : « depuis un mois » ne désigne pas le mois civil
    /// précédent. La plage personnalisée compte ses deux jours en entier, et un début choisi
    /// après la fin est remis dans l'ordre plutôt que de ne rien trouver.
    public mutating func setPeriod(
        _ period: SearchPeriod, customStart: Date, customEnd: Date, now: Date = Date(),
        calendar: Calendar = .current
    ) {
        switch period {
        case .any:
            periodStart = nil
            periodEnd = nil
        case .week:
            periodStart = calendar.date(byAdding: .day, value: -7, to: now)
            periodEnd = nil
        case .month:
            periodStart = calendar.date(byAdding: .month, value: -1, to: now)
            periodEnd = nil
        case .year:
            periodStart = calendar.date(byAdding: .year, value: -1, to: now)
            periodEnd = nil
        case .custom:
            let firstDay = calendar.startOfDay(for: min(customStart, customEnd))
            let lastDay = calendar.startOfDay(for: max(customStart, customEnd))
            periodStart = firstDay
            // La base garde les millisecondes : une fin à 23:59:59 laissait de côté une prise
            // de son lancée dans la dernière seconde du jour.
            periodEnd = calendar.date(byAdding: .day, value: 1, to: lastDay)?
                .addingTimeInterval(-0.001)
        }
    }
}
