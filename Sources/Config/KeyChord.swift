import CoreGraphics
import Foundation

/// One non-modifier key plus its modifiers, parsed from text like `"ctrl+alt+h"`.
struct KeyChord: Equatable {
    /// Virtual key code. Codes name physical keys at their ANSI (US) position.
    let keyCode: UInt32
    let modifiers: CGEventFlags
    /// Display name of the key, without modifiers.
    let key: String

    /// Returns nil for an unknown or missing key, or for a chord that would
    /// take an ordinary typing key away from every other app.
    static func parse(_ text: String) -> KeyChord? {
        let tokens = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = tokens.last, let keyCode = keyCodes[name] else { return nil }

        var modifiers: CGEventFlags = []
        for token in tokens.dropLast() {
            guard let flag = TabbedConfig.parseModifiers(token) else { return nil }
            modifiers.formUnion(flag)
        }
        let isFunctionKey = functionKeyCodes[name] != nil
        guard isFunctionKey || !modifiers.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]) else {
            return nil
        }
        return KeyChord(keyCode: keyCode, modifiers: modifiers,
                        key: name.count > 1 ? name.capitalized : name.uppercased())
    }

    private static let functionKeyCodes: [String: UInt32] = [
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111, "f13": 105,
        "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90
    ]

    private static let keyCodes: [String: UInt32] = functionKeyCodes.merging([
        "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4, "i": 34,
        "j": 38, "k": 40, "l": 37, "m": 46, "n": 45, "o": 31, "p": 35, "q": 12,
        "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7, "y": 16, "z": 6,
        "0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
        "8": 28, "9": 25,
        "space": 49, "tab": 48, "return": 36, "escape": 53, "delete": 51,
        "left": 123, "right": 124, "down": 125, "up": 126
    ]) { current, _ in current }
}
