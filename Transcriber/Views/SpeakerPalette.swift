import SwiftUI

/// Palette des locuteurs (DIA-04). Les teintes sont distinctes en clair comme en sombre
/// et restent distinguables en cas de daltonisme courant.
enum SpeakerPalette {

    static let colors: [Color] = [
        Color(red: 0.15, green: 0.47, blue: 0.85),
        Color(red: 0.86, green: 0.36, blue: 0.16),
        Color(red: 0.20, green: 0.62, blue: 0.42),
        Color(red: 0.60, green: 0.32, blue: 0.72),
        Color(red: 0.85, green: 0.60, blue: 0.10),
        Color(red: 0.24, green: 0.62, blue: 0.72),
        Color(red: 0.78, green: 0.30, blue: 0.50),
        Color(red: 0.45, green: 0.50, blue: 0.25),
        Color(red: 0.35, green: 0.40, blue: 0.75),
        Color(red: 0.70, green: 0.45, blue: 0.30),
    ]

    static func color(for index: Int) -> Color {
        colors[((index % colors.count) + colors.count) % colors.count]
    }
}
