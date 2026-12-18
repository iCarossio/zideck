import SwiftUI
import UIKit

enum Theme {
    static let background = adaptive(0xFFFFFF, 0x121418)
    static let surface = adaptive(0xF4F5F7, 0x1E2229)
    static let primaryText = adaptive(0x16181D, 0xF2F4F7)
    static let secondaryText = adaptive(0x5B6270, 0xA7AFBD)
    static let line = adaptive(0xE4E6EA, 0x373D49)
    static let accent = adaptive(0x0F766E, 0x64D3C4)
    static let accentFill = adaptive(0x0F766E, 0x107F75)
    static let onAccent = Color.white
    static let accentTint = adaptive(0xCFEDE9, 0x243D3B)
    static let success = accent
    static let warning = adaptive(0x865400, 0xF3BE6E)
    static let error = adaptive(0xB42318, 0xFF9B91)

    /// Pinyin tone colours: 1 green, 2 red, 3 purple, 4 blue; the neutral tone keeps the text colour.
    static func tone(_ number: Int) -> Color {
        switch number {
        case 1: adaptive(0x247145, 0x8AD7A1)
        case 2: adaptive(0xB42318, 0xFF9B91)
        case 3: adaptive(0x7944A5, 0xD6B2FF)
        case 4: adaptive(0x235F9E, 0x99C8FF)
        default: primaryText
        }
    }

    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let ruby: CGFloat = 2
    }

    enum Radius {
        static let dot: CGFloat = 4
        static let cell: CGFloat = 12
        static let field: CGFloat = 14
        static let button: CGFloat = 16
        static let card: CGFloat = 20
    }

    enum Size {
        static let touchTarget: CGFloat = 44
        static let field: CGFloat = 52
        static let button: CGFloat = 56
        static let audioIcon: CGFloat = 22
        static let verdictIcon: CGFloat = 20
        static let statusDot: CGFloat = 12
    }

    static let screenTitle = Font.largeTitle.bold()
    static let hanziHero = hanzi(148, relativeTo: .largeTitle)
    static let hanziTitle = hanzi(88, relativeTo: .title)
    static let hanziWord = hanzi(56, relativeTo: .title)
    static let hanziBody = hanzi(28, relativeTo: .body)
    static let hanziCell = hanzi(26, relativeTo: .body)
    static let hanziRow = hanzi(24, relativeTo: .body)
    static let pinyinTitle = Font.title
    static let pinyinWord = Font.title3
    static let pinyin = Font.footnote
    static let pinyinRow = Font.caption
    static let gloss = Font.title3.weight(.semibold)
    static let body = Font.body
    static let answer = Font.callout.weight(.semibold)
    static let detail = Font.subheadline
    static let caption = Font.footnote
    static let smallCaption = Font.caption
    static let interval = Font.caption2
    static let button = Font.body.weight(.semibold)
    static let audioIcon = Font.system(size: Size.audioIcon)
    static let verdictIcon = Font.system(size: Size.verdictIcon, weight: .semibold)

    private static func hanzi(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        .custom("PingFangSC-Regular", size: size, relativeTo: style)
    }

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
