import SwiftUI

enum AppTheme {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let secondaryBackground = Color(nsColor: .underPageBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let primaryText = Color.primary
    static let secondaryText = Color.secondary
    static let separator = Color(nsColor: .separatorColor)
    static let accent = Color.accentColor
    static let hover = Color.primary.opacity(0.055)
}

extension Color {
    static let biliPink = Color(red: 251 / 255, green: 114 / 255, blue: 153 / 255)
}
