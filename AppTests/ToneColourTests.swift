import SwiftUI
import UIKit
import XCTest
@testable import Hanzi

/// Pins the pinyin tone colours (owner feedback 3) and their contrast on the page background.
final class ToneColourTests: XCTestCase {
    private let expected: [(tone: Int, light: UInt32, dark: UInt32)] = [
        (1, 0x247145, 0x8AD7A1),
        (2, 0xB42318, 0xFF9B91),
        (3, 0x7944A5, 0xD6B2FF),
        (4, 0x235F9E, 0x99C8FF),
    ]

    func testToneColoursMatchTheMappingAndReadOnTheBackground() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let background = rgb(Theme.background, style)
            for entry in expected {
                let colour = rgb(Theme.tone(entry.tone), style)
                XCTAssertEqual(colour, style == .dark ? entry.dark : entry.light, "tone \(entry.tone), \(style)")
                let ratio = contrast(colour, background)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "tone \(entry.tone), \(style): \(ratio)")
            }
            for neutral in [0, 5] {
                XCTAssertEqual(rgb(Theme.tone(neutral), style), rgb(Theme.primaryText, style), "tone \(neutral), \(style)")
            }
        }
    }

    private func rgb(_ colour: Color, _ style: UIUserInterfaceStyle) -> UInt32 {
        let resolved = UIColor(colour).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    /// WCAG 2 contrast ratio of two sRGB colours.
    private func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let lighter = max(luminance(first), luminance(second))
        let darker = min(luminance(first), luminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
