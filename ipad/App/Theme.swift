import ReaderCore
import SwiftUI

struct Palette {
    let background: Color
    let surface: Color
    let ink: Color
    let muted: Color
    let accent: Color
    let highlight: Color
    let actionInk: Color
    let dark: Bool

    init(_ theme: Theme) {
        switch theme {
        case .light: self.init(0xFAF6F0, 0xE8D8C8, 0x282321, 0x785040, 0x805747, 0xC17C60)
        case .atelier: self.init(0xF7F8FC, 0xFFFFFF, 0x141724, 0x474D68, 0x1E54D4, 0x1D4ED8)
        case .dark: self.init(0x0B1214, 0x131E22, 0xF6FBFA, 0xB0C9C5, 0x6EE7B7, 0x5EEAD4, dark: true)
        case .amoled: self.init(0x000000, 0x090E14, 0xF5FAFF, 0xB4CADC, 0x00F5D4, 0x00E8C6, dark: true)
        case .abyss: self.init(0x060A17, 0x0E162B, 0xEFF6FF, 0xB1C5DE, 0x00E5FF, 0x22D3EE, dark: true)
        case .solaris: self.init(0x190C14, 0x26131E, 0xFFF6F0, 0xF0C5BB, 0xFF6B4A, 0xFF825C, dark: true)
        case .sakura: self.init(0x110E22, 0x1B1633, 0xFDF4FF, 0xD9BFEB, 0xFF4D8D, 0xFF66A1, dark: true)
        case .matcha: self.init(0x0C1712, 0x14241D, 0xF4FAF5, 0xB6D4C2, 0x52D68A, 0x65DF99, dark: true)
        case .nordic: self.init(0xECF3F9, 0xF8FBFF, 0x0F1D2D, 0x345368, 0x03669C, 0x075985)
        case .sepia: self.init(0xF4EAD5, 0xFCF6E8, 0x241A10, 0x694A33, 0x9A4409, 0x8F3F08)
        }
    }

    private init(_ bg: UInt32, _ surface: UInt32, _ text: UInt32, _ muted: UInt32, _ accent: UInt32,
                 _ highlight: UInt32, dark: Bool = false) {
        func color(_ hex: UInt32) -> Color {
            Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        }
        background = color(bg)
        self.surface = color(surface)
        ink = color(text)
        self.muted = color(muted)
        self.accent = color(accent)
        self.highlight = color(highlight)
        self.dark = dark
        actionInk = dark ? .black : .white
    }
}

extension EnvironmentValues {
    @Entry var palette = Palette(.light)
}

struct ReaderAction: ButtonStyle {
    @Environment(\.palette) private var palette
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? palette.actionInk : palette.ink)
            .padding(.horizontal, 15)
            .frame(minHeight: 44)
            .background(primary ? palette.accent : palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
