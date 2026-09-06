import Foundation

/// Écriture d'archives ZIP minimales (méthode « stored », sans compression).
///
/// Un fichier DOCX est une archive ZIP : plutôt que d'ajouter une dépendance ou d'appeler un
/// binaire externe, l'archive est produite ici, en quelques dizaines de lignes.
struct ZipArchive {

    private struct Entry {
        let name: String
        let data: Data
        let crc: UInt32
        var localHeaderOffset: UInt32 = 0
    }

    private var entries: [Entry] = []

    mutating func addFile(name: String, data: Data) {
        entries.append(Entry(name: name, data: data, crc: ZipArchive.crc32(data)))
    }

    mutating func addFile(name: String, string: String) {
        addFile(name: name, data: Data(string.utf8))
    }

    func data() -> Data {
        var output = Data()
        var written = entries

        for index in written.indices {
            written[index].localHeaderOffset = UInt32(output.count)
            let entry = written[index]
            let nameBytes = Data(entry.name.utf8)

            output.append(uint32: 0x0403_4b50)  // signature d'en-tête local
            output.append(uint16: 20)  // version minimale
            output.append(uint16: 0)  // drapeaux
            output.append(uint16: 0)  // méthode : stockage brut
            output.append(uint16: 0)  // heure
            output.append(uint16: 0)  // date
            output.append(uint32: entry.crc)
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint16: UInt16(nameBytes.count))
            output.append(uint16: 0)  // champ additionnel
            output.append(nameBytes)
            output.append(entry.data)
        }

        let centralDirectoryOffset = UInt32(output.count)
        for entry in written {
            let nameBytes = Data(entry.name.utf8)
            output.append(uint32: 0x0201_4b50)  // signature d'entrée centrale
            output.append(uint16: 20)  // version d'écriture
            output.append(uint16: 20)  // version minimale
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint32: entry.crc)
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint32: UInt32(entry.data.count))
            output.append(uint16: UInt16(nameBytes.count))
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint16: 0)
            output.append(uint32: 0)
            output.append(uint32: entry.localHeaderOffset)
            output.append(nameBytes)
        }
        let centralDirectorySize = UInt32(output.count) - centralDirectoryOffset

        output.append(uint32: 0x0605_4b50)  // fin du répertoire central
        output.append(uint16: 0)
        output.append(uint16: 0)
        output.append(uint16: UInt16(written.count))
        output.append(uint16: UInt16(written.count))
        output.append(uint32: centralDirectorySize)
        output.append(uint32: centralDirectoryOffset)
        output.append(uint16: 0)
        return output
    }

    // MARK: - CRC-32

    private static let table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    fileprivate mutating func append(uint16 value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    fileprivate mutating func append(uint32 value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
