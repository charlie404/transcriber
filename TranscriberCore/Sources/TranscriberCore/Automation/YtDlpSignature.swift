import CryptoKit
import Foundation
import Security

/// Vérification de la signature OpenPGP que le projet yt-dlp pose sur sa liste d'empreintes.
///
/// L'empreinte SHA-256 publiée avec chaque version écarte un fichier tronqué ou altéré en
/// chemin, pas une publication remplacée : un attaquant qui substitue le binaire substitue
/// aussi la liste d'empreintes. Seule la signature, faite par une clé que l'attaquant n'a
/// pas, rattache la liste au projet. L'application lance ensuite ce binaire elle-même, et
/// macOS lui prête alors les autorisations accordées à Transcriber (micro, enregistrement
/// de l'écran) : la vérification protège donc plus que le seul téléchargement.
///
/// Seul le cas publié par yt-dlp est pris en charge, et tout le reste est refusé : signature
/// de version 4 sur un document binaire, clé RSA, condensé SHA-256, SHA-384 ou SHA-512
/// (RFC 4880, sections 5.2 et 5.5). La clé publique est embarquée et sa propre empreinte est
/// contrôlée, pour qu'une altération du texte de la clé ne passe pas inaperçue.
enum YtDlpSignature {

    /// Empreinte de la clé de signature de yt-dlp, telle que la publie son README.
    static let expectedFingerprint = "AC0CBBE6848D6A873464AF4E57CF65933B5A7581"

    /// Clé publique de yt-dlp, recopiée de https://github.com/yt-dlp/yt-dlp/blob/master/public.key
    static let publicKeyArmor = """
        -----BEGIN PGP PUBLIC KEY BLOCK-----

        mQINBGP78C4BEAD0rF9zjGPAt0thlt5C1ebzccAVX7Nb1v+eqQjk+WEZdTETVCg3
        WAM5ngArlHdm/fZqzUgO+pAYrB60GKeg7ffUDf+S0XFKEZdeRLYeAaqqKhSibVal
        DjvOBOztu3W607HLETQAqA7wTPuIt2WqmpL60NIcyr27LxqmgdN3mNvZ2iLO+bP0
        nKR/C+PgE9H4ytywDa12zMx6PmZCnVOOOu6XZEFmdUxxdQ9fFDqd9LcBKY2LDOcS
        Yo1saY0YWiZWHtzVoZu1kOzjnS5Fjq/yBHJLImDH7pNxHm7s/PnaurpmQFtDFruk
        t+2lhDnpKUmGr/I/3IHqH/X+9nPoS4uiqQ5HpblB8BK+4WfpaiEg75LnvuOPfZIP
        KYyXa/0A7QojMwgOrD88ozT+VCkKkkJ+ijXZ7gHNjmcBaUdKK7fDIEOYI63Lyc6Q
        WkGQTigFffSUXWHDCO9aXNhP3ejqFWgGMtCUsrbkcJkWuWY7q5ARy/05HbSM3K4D
        U9eqtnxmiV1WQ8nXuI9JgJQRvh5PTkny5LtxqzcmqvWO9TjHBbrs14BPEO9fcXxK
        L/CFBbzXDSvvAgArdqqlMoncQ/yicTlfL6qzJ8EKFiqW14QMTdAn6SuuZTodXCTi
        InwoT7WjjuFPKKdvfH1GP4bnqdzTnzLxCSDIEtfyfPsIX+9GI7Jkk/zZjQARAQAB
        tDdTaW1vbiBTYXdpY2tpICh5dC1kbHAgc2lnbmluZyBrZXkpIDxjb250YWN0QGdy
        dWI0ay54eXo+iQJOBBMBCgA4FiEErAy75oSNaoc0ZK9OV89lkztadYEFAmP78C4C
        GwMFCwkIBwIGFQoJCAsCBBYCAwECHgECF4AACgkQV89lkztadYEVqQ//cW7TxhXg
        7Xbh2EZQzXml0egn6j8QaV9KzGragMiShrlvTO2zXfLXqyizrFP4AspgjSn/4NrI
        8mluom+Yi+qr7DXT4BjQqIM9y3AjwZPdywe912Lxcw52NNoPZCm24I9T7ySc8lmR
        FQvZC0w4H/VTNj/2lgJ1dwMflpwvNRiWa5YzcFGlCUeDIPskLx9++AJE+xwU3LYm
        jQQsPBqpHHiTBEJzMLl+rfd9Fg4N+QNzpFkTDW3EPerLuvJniSBBwZthqxeAtw4M
        UiAXh6JvCc2hJkKCoygRfM281MeolvmsGNyQm+axlB0vyldiPP6BnaRgZlx+l6MU
        cPqgHblb7RW5j9lfr6OYL7SceBIHNv0CFrt1OnkGo/tVMwcs8LH3Ae4a7UJlIceL
        V54aRxSsZU7w4iX+PB79BWkEsQzwKrUuJVOeL4UDwWajp75OFaUqbS/slDDVXvK5
        OIeuth3mA/adjdvgjPxhRQjA3l69rRWIJDrqBSHldmRsnX6cvXTDy8wSXZgy51lP
        m4IVLHnCy9m4SaGGoAsfTZS0cC9FgjUIyTyrq9M67wOMpUxnuB0aRZgJE1DsI23E
        qdvcSNVlO+39xM/KPWUEh6b83wMn88QeW+DCVGWACQq5N3YdPnAJa50617fGbY6I
        gXIoRHXkDqe23PZ/jURYCv0sjVtjPoVC+bg=
        =bJkn
        -----END PGP PUBLIC KEY BLOCK-----
        """

    /// Raisons d'un refus. Elles servent au diagnostic et aux tests ; l'utilisateur, lui,
    /// reçoit un seul message : rien n'a été installé.
    enum Failure: Error, Equatable {
        case malformedKey
        case unexpectedKeyFingerprint
        case malformedSignature
        case unsupportedSignature
        case signedByAnotherKey
        case digestMismatch
        case invalidSignature
    }

    /// Clé publique RSA lue dans un paquet OpenPGP de version 4.
    struct PublicKey {
        let modulus: Data
        let exponent: Data
        let fingerprint: Data

        var keyID: Data { fingerprint.suffix(8) }
    }

    /// Vérifie que `signature` (format binaire, fichier `.sig`) signe `document` avec la clé
    /// de yt-dlp. Lève une `Failure` sinon.
    static func verify(document: Data, signature: Data) throws {
        let key = try publicKey()
        try verify(document: document, signature: signature, key: key)
    }

    static func publicKey() throws -> PublicKey {
        let key = try parsePublicKey(dearmor(publicKeyArmor))
        guard hex(key.fingerprint) == expectedFingerprint else {
            throw Failure.unexpectedKeyFingerprint
        }
        return key
    }

    // MARK: - Vérification

    static func verify(document: Data, signature signatureData: Data, key: PublicKey) throws {
        guard let packet = try packets(in: signatureData).first, packet.tag == 2 else {
            throw Failure.malformedSignature
        }
        let body = packet.body
        guard body.count > 6 else { throw Failure.malformedSignature }
        let bytes = [UInt8](body)
        // Version 4, document binaire (type 0x00), clé RSA (1 ou 3).
        guard bytes[0] == 4, bytes[1] == 0x00, bytes[2] == 1 || bytes[2] == 3 else {
            throw Failure.unsupportedSignature
        }
        let hashAlgorithm = bytes[3]
        let hashedLength = Int(bytes[4]) << 8 | Int(bytes[5])
        let hashedEnd = 6 + hashedLength
        guard bytes.count >= hashedEnd + 2 else { throw Failure.malformedSignature }
        let hashedSubpackets = Array(bytes[6..<hashedEnd])
        let unhashedLength = Int(bytes[hashedEnd]) << 8 | Int(bytes[hashedEnd + 1])
        let unhashedEnd = hashedEnd + 2 + unhashedLength
        guard bytes.count >= unhashedEnd + 2 else { throw Failure.malformedSignature }
        let unhashedSubpackets = Array(bytes[(hashedEnd + 2)..<unhashedEnd])
        let leftBits = Array(bytes[unhashedEnd..<(unhashedEnd + 2)])
        var cursor = unhashedEnd + 2
        guard let signatureValue = readMPI(bytes, at: &cursor) else {
            throw Failure.malformedSignature
        }

        // L'émetteur doit être la clé de yt-dlp : empreinte complète quand elle est donnée,
        // sinon identifiant court.
        let issuer = try issuerIdentity(hashed: hashedSubpackets, unhashed: unhashedSubpackets)
        switch issuer {
        case .fingerprint(let fingerprint):
            guard fingerprint == key.fingerprint else { throw Failure.signedByAnotherKey }
        case .keyID(let identifier):
            guard identifier == key.keyID else { throw Failure.signedByAnotherKey }
        }

        // Condensé : document, partie signée de l'en-tête, puis la remorque de la version 4.
        var trailer = Data(bytes[0..<hashedEnd])
        let signedLength = UInt32(hashedEnd)
        trailer.append(contentsOf: [0x04, 0xFF])
        trailer.append(contentsOf: withUnsafeBytes(of: signedLength.bigEndian) { Array($0) })

        let digest: Data
        let algorithm: SecKeyAlgorithm
        switch hashAlgorithm {
        case 8:
            var hasher = SHA256()
            hasher.update(data: document)
            hasher.update(data: trailer)
            digest = Data(hasher.finalize())
            algorithm = .rsaSignatureDigestPKCS1v15SHA256
        case 9:
            var hasher = SHA384()
            hasher.update(data: document)
            hasher.update(data: trailer)
            digest = Data(hasher.finalize())
            algorithm = .rsaSignatureDigestPKCS1v15SHA384
        case 10:
            var hasher = SHA512()
            hasher.update(data: document)
            hasher.update(data: trailer)
            digest = Data(hasher.finalize())
            algorithm = .rsaSignatureDigestPKCS1v15SHA512
        default:
            throw Failure.unsupportedSignature
        }
        // Les deux premiers octets du condensé figurent en clair : un écart dit que le document
        // n'est pas celui qui a été signé, avant même le calcul RSA.
        guard Array(digest.prefix(2)) == leftBits else { throw Failure.digestMismatch }

        let secKey = try makeSecKey(key)
        // Un entier OpenPGP perd ses zéros de tête ; RSA attend une signature de la taille
        // du module.
        var padded = Data(repeating: 0, count: max(0, key.modulus.count - signatureValue.count))
        padded.append(signatureValue)
        var error: Unmanaged<CFError>?
        guard
            SecKeyVerifySignature(secKey, algorithm, digest as CFData, padded as CFData, &error)
        else {
            _ = error?.takeRetainedValue()
            throw Failure.invalidSignature
        }
    }

    private enum Issuer {
        case fingerprint(Data)
        case keyID(Data)
    }

    private static func issuerIdentity(hashed: [UInt8], unhashed: [UInt8]) throws -> Issuer {
        var keyID: Data?
        for area in [hashed, unhashed] {
            for (type, data) in try subpackets(area) {
                switch type {
                case 33 where data.count == 21 && data.first == 4:
                    return .fingerprint(Data(data.dropFirst()))
                case 16 where data.count == 8:
                    keyID = keyID ?? Data(data)
                default:
                    continue
                }
            }
        }
        guard let keyID else { throw Failure.malformedSignature }
        return .keyID(keyID)
    }

    /// Sous-paquets d'une zone de signature : (type sans le bit « critique », contenu).
    private static func subpackets(_ area: [UInt8]) throws -> [(UInt8, [UInt8])] {
        var result: [(UInt8, [UInt8])] = []
        var index = 0
        while index < area.count {
            let first = Int(area[index])
            var length: Int
            if first < 192 {
                length = first
                index += 1
            } else if first < 255 {
                guard index + 1 < area.count else { throw Failure.malformedSignature }
                length = ((first - 192) << 8) + Int(area[index + 1]) + 192
                index += 2
            } else {
                guard index + 4 < area.count else { throw Failure.malformedSignature }
                length = area[(index + 1)...(index + 4)].reduce(0) { $0 << 8 | Int($1) }
                index += 5
            }
            guard length >= 1, index + length <= area.count else {
                throw Failure.malformedSignature
            }
            result.append((area[index] & 0x7F, Array(area[(index + 1)..<(index + length)])))
            index += length
        }
        return result
    }

    // MARK: - Clé publique

    /// Retire l'armure ASCII : en-têtes facultatifs, ligne vide, base64, puis somme CRC24.
    static func dearmor(_ armored: String) throws -> Data {
        var inBody = false
        var sawBlankLine = false
        var base64 = ""
        for rawLine in armored.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("-----BEGIN PGP") {
                inBody = true
                continue
            }
            guard inBody else { continue }
            if line.hasPrefix("-----END PGP") { break }
            if !sawBlankLine {
                if line.isEmpty { sawBlankLine = true }
                continue
            }
            if line.hasPrefix("=") { break }
            base64 += line
        }
        guard let data = Data(base64Encoded: base64), !data.isEmpty else {
            throw Failure.malformedKey
        }
        return data
    }

    static func parsePublicKey(_ data: Data) throws -> PublicKey {
        guard let packet = try packets(in: data).first(where: { $0.tag == 6 }) else {
            throw Failure.malformedKey
        }
        let bytes = [UInt8](packet.body)
        // Version 4, date de création sur quatre octets, algorithme RSA.
        guard bytes.count > 6, bytes[0] == 4, [1, 2, 3].contains(bytes[5]) else {
            throw Failure.malformedKey
        }
        var cursor = 6
        guard let modulus = readMPI(bytes, at: &cursor),
            let exponent = readMPI(bytes, at: &cursor)
        else { throw Failure.malformedKey }

        // Empreinte v4 : SHA-1 de 0x99, de la longueur du paquet sur deux octets, puis du
        // paquet. C'est l'empreinte que publie yt-dlp.
        var hashed = Data([0x99, UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)])
        hashed.append(packet.body)
        let fingerprint = Data(Insecure.SHA1.hash(data: hashed))
        return PublicKey(modulus: modulus, exponent: exponent, fingerprint: fingerprint)
    }

    /// Clé RSA au format PKCS #1 (`SEQUENCE { modulus, exponent }`), que le framework
    /// Security sait importer.
    private static func makeSecKey(_ key: PublicKey) throws -> SecKey {
        func derInteger(_ value: Data) -> Data {
            var bytes = [UInt8](value)
            while bytes.count > 1, bytes[0] == 0 { bytes.removeFirst() }
            if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
            return derElement(tag: 0x02, content: Data(bytes))
        }
        let sequence = derElement(
            tag: 0x30, content: derInteger(key.modulus) + derInteger(key.exponent))
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: key.modulus.count * 8,
        ]
        var error: Unmanaged<CFError>?
        guard
            let secKey = SecKeyCreateWithData(
                sequence as CFData, attributes as CFDictionary, &error)
        else {
            _ = error?.takeRetainedValue()
            throw Failure.malformedKey
        }
        return secKey
    }

    private static func derElement(tag: UInt8, content: Data) -> Data {
        var element = Data([tag])
        let length = content.count
        if length < 0x80 {
            element.append(UInt8(length))
        } else {
            var lengthBytes: [UInt8] = []
            var remaining = length
            while remaining > 0 {
                lengthBytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            element.append(0x80 | UInt8(lengthBytes.count))
            element.append(contentsOf: lengthBytes)
        }
        element.append(content)
        return element
    }

    // MARK: - Paquets

    struct Packet {
        let tag: UInt8
        let body: Data
    }

    /// Découpe une suite de paquets OpenPGP, ancien et nouveau format d'en-tête. Les
    /// longueurs partielles, qui ne servent qu'aux données en flux, sont refusées.
    static func packets(in data: Data) throws -> [Packet] {
        let bytes = [UInt8](data)
        var result: [Packet] = []
        var index = 0
        while index < bytes.count {
            let header = bytes[index]
            guard header & 0x80 != 0 else { throw Failure.malformedSignature }
            index += 1
            let tag: UInt8
            var length: Int
            if header & 0x40 != 0 {
                tag = header & 0x3F
                guard index < bytes.count else { throw Failure.malformedSignature }
                let first = Int(bytes[index])
                if first < 192 {
                    length = first
                    index += 1
                } else if first < 224 {
                    guard index + 1 < bytes.count else { throw Failure.malformedSignature }
                    length = ((first - 192) << 8) + Int(bytes[index + 1]) + 192
                    index += 2
                } else if first == 255 {
                    guard index + 4 < bytes.count else { throw Failure.malformedSignature }
                    length = bytes[(index + 1)...(index + 4)].reduce(0) { $0 << 8 | Int($1) }
                    index += 5
                } else {
                    throw Failure.malformedSignature
                }
            } else {
                tag = (header >> 2) & 0x0F
                let lengthType = header & 0x03
                let sizes = [1, 2, 4]
                guard lengthType < 3, index + sizes[Int(lengthType)] <= bytes.count else {
                    throw Failure.malformedSignature
                }
                let size = sizes[Int(lengthType)]
                length = bytes[index..<(index + size)].reduce(0) { $0 << 8 | Int($1) }
                index += size
            }
            guard index + length <= bytes.count else { throw Failure.malformedSignature }
            result.append(Packet(tag: tag, body: Data(bytes[index..<(index + length)])))
            index += length
        }
        return result
    }

    /// Entier multiprécision : longueur en bits sur deux octets, puis les octets.
    private static func readMPI(_ bytes: [UInt8], at cursor: inout Int) -> Data? {
        guard cursor + 2 <= bytes.count else { return nil }
        let bits = Int(bytes[cursor]) << 8 | Int(bytes[cursor + 1])
        let count = (bits + 7) / 8
        cursor += 2
        guard count > 0, cursor + count <= bytes.count else { return nil }
        defer { cursor += count }
        return Data(bytes[cursor..<(cursor + count)])
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }
}
