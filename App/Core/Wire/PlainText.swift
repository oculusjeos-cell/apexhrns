import Foundation

/// The one rule for text a person decides on: what is read must be what runs. The screens and the
/// notification extension both use it.
extension String {
    /// Every character shows, in the order it is in, and all of it fits. Only such a text may carry an Allow at a glance.
    /// Letters written from right to left turn the text around them, so they need the whole screen too.
    func isPlainlyReadable(upTo limit: Int = 500, lines: Int = 10) -> Bool {
        guard unicodeScalars.count <= limit, unicodeScalars.count(where: { $0 == "\n" }) < lines else { return false }
        var marks = 0
        return unicodeScalars.allSatisfy { scalar in
            marks = scalar.isMark ? marks + 1 : 0
            return marks <= Unicode.Scalar.maxMarks && scalar.isPlain
        }
    }

    /// The same text with everything that hides, or moves other characters, written out like `<U+202E>`.
    /// A plainly readable text comes back as it is.
    var markingHidden: String {
        var text = ""
        var last: Unicode.Scalar = " "
        var marks = 0
        let scalars = Array(unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            // Windows ends its lines with two characters, and the first says nothing.
            if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { continue }
            marks = scalar.isMark ? marks + 1 : 0
            // The joiner and the picture selector inside an emoji are part of it.
            let isInEmoji = (scalar.value == 0x200D || scalar.value == 0xFE0F) && last.value > 0x2000 && last.properties.isEmoji
            if (scalar.isHidden && !isInEmoji) || (marks > Unicode.Scalar.maxMarks && !isInEmoji) {
                text += "<U+" + String(scalar.value, radix: 16, uppercase: true) + ">"
            } else {
                text.unicodeScalars.append(scalar)
            }
            if !isInEmoji { last = scalar }
        }
        return text
    }

    /// For the body of a notification. Apple's documentation asks for `%%` where a percent sign is meant.
    /// By code point: a percent sign with an accent on it is another character, and still a percent sign to iOS.
    var escapingPercent: String {
        var text = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            text.append(scalar)
            if scalar == "%" { text.append(scalar) }
        }
        return String(text)
    }
}

extension Unicode.Scalar {
    fileprivate static let maxMarks = 2

    fileprivate var isPlain: Bool {
        if value < 0x80 { return (0x20...0x7E).contains(value) || self == "\n" }
        guard !isHidden, !isRightToLeft else { return false }
        return switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark,
             .decimalNumber, .letterNumber, .otherNumber, .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }

    fileprivate var isMark: Bool {
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark: true
        default: false
        }
    }

    /// Draws nothing, or moves what is around it.
    var isHidden: Bool {
        // The blank Braille cell, a note without a head and the place of a missing picture: symbols that draw nothing.
        if properties.isDefaultIgnorableCodePoint || [0x2800, 0x1D159, 0xFFFC].contains(value) { return true }
        return switch properties.generalCategory {
        case .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: true
        case .spaceSeparator: self != " "
        case .control: self != "\n" && self != "\t"
        default: false
        }
    }

    /// The blocks of the right to left scripts.
    fileprivate var isRightToLeft: Bool {
        switch value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }
}
