import Foundation

/// Partie du texte en direct à afficher pendant un enregistrement.
///
/// Le texte en direct était un seul bloc remis en page en entier à chaque tranche de quatre
/// secondes : mesuré par TextKit, 29 ms pour une heure de parole et 158 ms pour six, un coût
/// qui grandit avec la séance. Le direct sert à voir ce qui se dit maintenant ; le document
/// complet sort du traitement. Seule la fin s'affiche donc, coupée sur une frontière de mot.
public enum LiveTextWindow {

    /// Environ quatre minutes de parole à 150 mots par minute.
    public static let defaultLimit = 4000

    public static func tail(of text: String, limit: Int = defaultLimit)
        -> (text: String, isTruncated: Bool)
    {
        guard limit > 0, text.count > limit else { return (text, false) }
        let start = text.index(text.endIndex, offsetBy: -limit)
        var visible = text[start...]
        // Un mot coupé en tête se lirait comme un mot inconnu : on repart du suivant.
        if start != text.startIndex, !text[text.index(before: start)].isWhitespace,
            let space = visible.firstIndex(where: \.isWhitespace)
        {
            visible = visible[space...]
        }
        return (visible.trimmingCharacters(in: .whitespacesAndNewlines), true)
    }
}
