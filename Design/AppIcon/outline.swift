// Tire les calques du document Icon Composer (Transcriber/Resources/AppIcon.icon) du
// master svg/light.svg, pour que la géométrie du motif n'ait qu'une source.
//
// usage : swift outline.swift <light.svg> <dossier Assets du .icon>
//
// Les traits deviennent des contours pleins. Icon Composer remplit la géométrie d'un
// calque pour le teinter et pour calculer ses reflets : un chemin ouvert y est refermé
// par sa corde. Avec les traits d'origine, une bande claire traversait l'onde à hauteur
// de la ligne du milieu (reflet de cette corde) et, en apparence sombre, l'espace entre
// l'onde et sa corde se remplissait. Un contour plein n'a pas d'intérieur implicite.
// Le dessin est plein cadre (0 à 1024) : Icon Composer applique lui-même la forme de
// l'icône, l'ombre et les reflets, d'où l'absence de découpe et de filtre.

import CoreGraphics
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write("usage : swift outline.swift <light.svg> <dossier Assets>\n".data(using: .utf8)!)
    exit(2)
}
let master = try String(contentsOfFile: arguments[1], encoding: .utf8)
let assets = URL(fileURLWithPath: arguments[2], isDirectory: true)

func capture(_ pattern: String) -> String {
    let regex = try! NSRegularExpression(pattern: pattern)
    let range = NSRange(master.startIndex..., in: master)
    guard let match = regex.firstMatch(in: master, range: range),
          let group = Range(match.range(at: 1), in: master) else {
        FileHandle.standardError.write("introuvable dans le master : \(pattern)\n".data(using: .utf8)!)
        exit(1)
    }
    return String(master[group])
}

// Commandes absolues M, L, H, V, C, Z : celles qu'emploie le motif.
func parse(_ d: String) -> CGMutablePath {
    let path = CGMutablePath()
    let scanner = Scanner(string: d)
    scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,\n\t")
    var command: Character = "M"
    var current = CGPoint.zero
    func number() -> CGFloat {
        guard let value = scanner.scanDouble() else { fatalError("nombre attendu dans « \(d) »") }
        return CGFloat(value)
    }
    while !scanner.isAtEnd {
        let mark = scanner.currentIndex
        if let c = scanner.scanCharacter(), "MLHVCZ".contains(c) {
            command = c
        } else {
            scanner.currentIndex = mark
        }
        switch command {
        case "M": current = CGPoint(x: number(), y: number()); path.move(to: current); command = "L"
        case "L": current = CGPoint(x: number(), y: number()); path.addLine(to: current)
        case "H": current.x = number(); path.addLine(to: current)
        case "V": current.y = number(); path.addLine(to: current)
        case "C":
            let c1 = CGPoint(x: number(), y: number())
            let c2 = CGPoint(x: number(), y: number())
            current = CGPoint(x: number(), y: number())
            path.addCurve(to: current, control1: c1, control2: c2)
        case "Z": path.closeSubpath()
        default: fatalError("commande SVG non prise en charge : \(command)")
        }
    }
    return path
}

func svgData(_ path: CGPath) -> String {
    var d = ""
    func f(_ p: CGPoint) -> String { String(format: "%.2f %.2f", p.x, p.y) }
    path.applyWithBlock { element in
        let p = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: d += "M\(f(p[0]))"
        case .addLineToPoint: d += "L\(f(p[0]))"
        case .addQuadCurveToPoint: d += "Q\(f(p[0])) \(f(p[1]))"
        case .addCurveToPoint: d += "C\(f(p[0])) \(f(p[1])) \(f(p[2]))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return d
}

let width = CGFloat(Double(capture(#"<g filter="url\(#shadow\)"[^>]*stroke-width="([0-9.]+)""#))!)
for id in ["wave", "line"] {
    let stroke = parse(capture(#"<path id="\#(id)"[^>]* d="([^"]+)""#))
        .copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    // normalized() fusionne les recouvrements : une seule silhouette, sans sous-chemin qui
    // se croise là où l'onde rejoint la ligne du milieu.
    let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path fill="#FFFFFF" d="\(svgData(stroke.normalized()))"/></svg>

    """
    let file = assets.appendingPathComponent("\(id).svg")
    try svg.write(to: file, atomically: true, encoding: .utf8)
    print("écrit \(file.path)")
}
