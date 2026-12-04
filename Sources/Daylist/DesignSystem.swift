import AppKit
import DaylistCore
import SwiftUI

enum DaylistStyle {
    static let accent = Color(light: 0xD71449, dark: 0xFF8399)
    static let accentPressed = Color(light: 0xB71340, dark: 0xFFADBC)
    static let accentDisabled = Color(light: 0xF7DDE3, dark: 0x462A33)
    static let onAccent = Color(light: 0xFFFFFF, dark: 0x300D19)
    static let accentInk = Color(light: 0xAE2045, dark: 0xFF9CB0)
    static let blush = Color(light: 0xFFF0F1, dark: 0x352127)
    static let selection = Color(light: 0xE9E8EE, dark: 0x2A2B30)
    static let focus = Color(light: 0x5E6AD2, dark: 0xA1AAFF)
    static let ink = Color(light: 0x202128, dark: 0xF7F8F8)
    static let body = Color(light: 0x42444F, dark: 0xD0D6E0)
    static let muted = Color(light: 0x616470, dark: 0xA1A5B0)
    static let disabled = Color(light: 0x838691, dark: 0x818593)
    static let border = Color(light: 0xD6D7DF, dark: 0x393B43)
    static let divider = Color(light: 0xE5E6EB, dark: 0x2B2D33)
    static let canvas = Color(light: 0xFFFFFF, dark: 0x0F1011)
    static let card = Color(light: 0xFFFFFF, dark: 0x18191B)
    static let sidebar = Color(light: 0xF8F7F6, dark: 0x141516)
    static let soft = Color(light: 0xF6F5F5, dark: 0x1E1F23)
    static let strong = Color(light: 0xE9EAF0, dark: 0x2C2E34)
    static let priority = Color(light: 0x94521D, dark: 0xEDB479)
    static let connected = Color(light: 0x25734E, dark: 0x81C9A2)
    static let error = Color(light: 0xA23943, dark: 0xF59CA4)
    static let controlRadius: CGFloat = 8
    static let cardRadius: CGFloat = 14
    static let pageInset: CGFloat = 32
}

private extension Color {
    init(light: UInt32, dark: UInt32) {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                    green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let lightColor = rgb(light), darkColor = rgb(dark)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        })
    }
}

struct DaylistButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind = .primary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : 15)
            .frame(minHeight: compact ? 28 : 34)
        if kind == .primary {
            label.daylistPill(fill: background(pressed: configuration.isPressed)).contentShape(Capsule())
        } else {
            label.daylistControl(fill: background(pressed: configuration.isPressed), border: DaylistStyle.border)
                .contentShape(Rectangle())
        }
    }

    private var foreground: Color {
        if kind == .primary { return isEnabled ? DaylistStyle.onAccent : DaylistStyle.muted }
        return isEnabled ? DaylistStyle.ink : DaylistStyle.disabled
    }

    private func background(pressed: Bool) -> Color {
        if kind == .primary {
            return !isEnabled ? DaylistStyle.accentDisabled : (pressed ? DaylistStyle.accentPressed : DaylistStyle.accent)
        }
        return pressed ? DaylistStyle.strong : DaylistStyle.card
    }
}

struct RoundButtonStyle: ButtonStyle {
    var prominent = false
    var size: CGFloat = 36
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(isEnabled ? (prominent ? DaylistStyle.onAccent : DaylistStyle.ink) : DaylistStyle.muted)
            .frame(width: size, height: size)
            .background(fill(pressed: configuration.isPressed), in: Circle())
            .contentShape(Circle())
    }

    private func fill(pressed: Bool) -> Color {
        if prominent {
            return !isEnabled ? DaylistStyle.accentDisabled : (pressed ? DaylistStyle.accentPressed : DaylistStyle.accent)
        }
        return pressed ? DaylistStyle.divider : DaylistStyle.soft
    }
}

private extension Bundle {
    static var daylistArtwork: Bundle { main.bundleURL.pathExtension == "app" ? main : .module }
}

struct DaylistMark: View {
    private static let artwork: NSImage? = {
        let bundle = Bundle.daylistArtwork
        let url = bundle.url(forResource: "DaylistIcon", withExtension: "icns") ?? bundle.url(forResource: "DaylistIcon", withExtension: "png")
        return url.flatMap(NSImage.init(contentsOf:))
    }()
    var size: CGFloat = 32
    var body: some View {
        Group {
            if let artwork = Self.artwork {
                Image(nsImage: artwork).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "checklist")
                    .font(.system(size: size * 0.72, weight: .medium)).foregroundStyle(DaylistStyle.accent)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct ConnectorIcon: View {
    let source: TaskSource
    var size: CGFloat = 40
    var tiled = true

    var body: some View {
        Image(systemName: source.symbol)
            .font(.system(size: size * (tiled ? 0.6 : 0.8)))
            .foregroundStyle(DaylistStyle.body)
            .frame(width: size, height: size)
            .background {
                if tiled {
                    RoundedRectangle(cornerRadius: 10).fill(DaylistStyle.card)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DaylistStyle.divider))
                }
            }
            .accessibilityHidden(true)
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(DaylistStyle.divider).frame(height: 1).accessibilityHidden(true)
    }
}

extension View {
    func daylistControl(fill: Color, border: Color) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: DaylistStyle.controlRadius))
            .overlay {
                RoundedRectangle(cornerRadius: DaylistStyle.controlRadius).strokeBorder(border).allowsHitTesting(false)
            }
    }

    func daylistPill(fill: Color, border: Color? = nil, borderWidth: CGFloat = 1) -> some View {
        background {
            Capsule(style: .circular).fill(border ?? fill)
                .overlay {
                    if border != nil { Capsule(style: .circular).fill(fill).padding(borderWidth) }
                }
                .allowsHitTesting(false)
        }
    }

    func daylistAppearance(dark: Bool) -> some View {
        tint(DaylistStyle.accent)
            .environment(\.colorScheme, dark ? .dark : .light)
            .preferredColorScheme(dark ? .dark : .light)
    }

    func daylistCard(fill: Color = DaylistStyle.card, border: Color = DaylistStyle.border) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: DaylistStyle.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: DaylistStyle.cardRadius).strokeBorder(border, lineWidth: 1).allowsHitTesting(false))
    }
}
