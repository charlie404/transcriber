import Foundation
import GRDB

/// Tokeniseur de la recherche plein texte : unicode61, plus un découpage des écritures qui
/// ne séparent pas leurs mots par des espaces.
///
/// unicode61 ne coupe une suite d'idéogrammes ou de kana qu'aux espaces et à la ponctuation.
/// En japonais et en chinois, une phrase entière devenait donc un seul jeton, et un mot n'était
/// trouvé que s'il ouvrait la phrase : « 東京 » ne trouvait pas « 今日は東京で会議があります ».
/// Chaque idéogramme et chaque kana devient ici un jeton à part. Une requête passe par le même
/// découpage, et FTS5 traite une chaîne qui produit plusieurs jetons comme une phrase :
/// « 東京 » cherche 東 immédiatement suivi de 京, à n'importe quel endroit du texte.
///
/// Chaque morceau garde sa position exacte dans le texte d'origine : l'extrait d'un résultat
/// surligne « 東京 », et non toute la phrase dont il faisait partie.
///
/// Le hangûl reste entier : le coréen sépare ses mots par des espaces, et la recherche par
/// préfixe y trouve déjà un nom suivi de sa particule.
final class FullTextTokenizer: FTS5CustomTokenizer {
    static let name = "transcriber"

    private let wrapped: any FTS5Tokenizer

    init(db: Database, arguments: [String]) throws {
        // Mêmes réglages que les index d'origine : la recherche sans accents (« ete » trouve
        // « été ») ne change pas pour les langues à espaces.
        wrapped = try db.makeTokenizer(.unicode61(diacritics: .remove))
    }

    func tokenize(
        context: UnsafeMutableRawPointer?, tokenization: FTS5Tokenization,
        pText: UnsafePointer<CChar>?, nText: CInt, tokenCallback: @escaping FTS5TokenCallback
    ) -> CInt {
        // Le rappel passé à unicode61 est une fonction C : il ne capture rien, et reçoit par
        // le contexte ce qu'il lui faut pour transmettre les jetons à FTS5.
        var relay = Relay(context: context, text: pText, forward: tokenCallback)
        return withUnsafeMutablePointer(to: &relay) { pointer in
            wrapped.tokenize(
                context: UnsafeMutableRawPointer(pointer), tokenization: tokenization,
                pText: pText, nText: nText
            ) { pointer, flags, pToken, nToken, iStart, iEnd in
                guard let relay = pointer?.assumingMemoryBound(to: Relay.self).pointee else {
                    return ResultCode.SQLITE_ERROR.rawValue
                }
                return relay.split(flags: flags, token: pToken, length: nToken, start: iStart, end: iEnd)
            }
        }
    }

    /// Transmet à FTS5 les jetons de unicode61, découpés au besoin.
    private struct Relay {
        let context: UnsafeMutableRawPointer?
        let text: UnsafePointer<CChar>?
        let forward: FTS5TokenCallback

        func split(
            flags: CInt, token: UnsafePointer<CChar>?, length: CInt, start: CInt, end: CInt
        ) -> CInt {
            guard let token, let text, length > 0, end > start else {
                return forward(context, flags, token, length, start, end)
            }
            let folded = String(
                decoding: UnsafeRawBufferPointer(start: token, count: Int(length)), as: UTF8.self)
            guard folded.unicodeScalars.contains(where: FullTextTokenizer.isSplit) else {
                return forward(context, flags, token, length, start, end)
            }
            let original = String(
                decoding: UnsafeRawBufferPointer(start: text + Int(start), count: Int(end - start)),
                as: UTF8.self)
            let foldedPieces = FullTextTokenizer.pieces(of: folded)
            let originalPieces = FullTextTokenizer.pieces(of: original)
            // unicode61 ne plie ni ne désaccentue les idéogrammes et les kana : les deux
            // découpages se répondent morceau pour morceau. S'ils divergeaient malgré tout,
            // chaque morceau garderait les bornes du jeton entier, ce qui ne nuit qu'au
            // surlignage.
            let aligned = foldedPieces.count == originalPieces.count
            // Seul le premier morceau garde les indicateurs d'origine : un jeton « colocalisé »
            // désigne un synonyme du précédent, ce que les morceaux suivants ne sont pas.
            var pieceFlags = flags
            for (index, piece) in foldedPieces.enumerated() {
                let range = aligned ? originalPieces[index].range : 0..<Int(end - start)
                let code = Array(piece.text.utf8).withUnsafeBufferPointer { bytes -> CInt in
                    guard let base = bytes.baseAddress else { return ResultCode.SQLITE_OK.rawValue }
                    return base.withMemoryRebound(to: CChar.self, capacity: bytes.count) { pointer in
                        forward(
                            context, pieceFlags, pointer, CInt(bytes.count),
                            start + CInt(range.lowerBound), start + CInt(range.upperBound))
                    }
                }
                guard code == ResultCode.SQLITE_OK.rawValue else { return code }
                pieceFlags = 0
            }
            return ResultCode.SQLITE_OK.rawValue
        }
    }

    /// Morceaux d'un jeton : chaque idéogramme ou kana seul, et les suites d'autres
    /// caractères, avec leur place en octets UTF-8.
    static func pieces(of text: String) -> [(text: String, range: Range<Int>)] {
        var result: [(text: String, range: Range<Int>)] = []
        var run = String.UnicodeScalarView()
        var runStart = 0
        var offset = 0
        for scalar in text.unicodeScalars {
            let width = UTF8.width(scalar)
            if isSplit(scalar) {
                if !run.isEmpty {
                    result.append((String(run), runStart..<offset))
                    run = String.UnicodeScalarView()
                }
                result.append((String(scalar), offset..<(offset + width)))
            } else {
                if run.isEmpty { runStart = offset }
                run.append(scalar)
            }
            offset += width
        }
        if !run.isEmpty { result.append((String(run), runStart..<offset)) }
        return result
    }

    /// Idéogrammes chinois et japonais, hiragana et katakana.
    static func isSplit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
            return true
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    /// Longueur d'un extrait, en jetons.
    ///
    /// FTS5 compte en jetons : douze mots en français, mais douze caractères en japonais, soit
    /// quelques mots seulement. Une requête en idéogrammes ou en kana élargit donc la fenêtre.
    static func snippetLength(for query: String) -> Int {
        query.unicodeScalars.contains(where: isSplit) ? 32 : 12
    }

    /// Vrai si la requête produit au moins un jeton qui vaille d'être cherché.
    ///
    /// Une lettre latine seule désigne la moitié de l'index ; un idéogramme seul est un mot à
    /// part entière (猫, le chat), qu'un seuil de deux caractères empêchait de chercher.
    static func isSearchable(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 2 || trimmed.unicodeScalars.contains(where: isSplit)
    }
}
