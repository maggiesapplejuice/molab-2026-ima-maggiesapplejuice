import SwiftUI
import UIKit

/// The app's typefaces, in one place. A kid-crayon look:
///  - Gochi Hand: thick crayon marker, for headlines, big times and emphasis.
///  - Mynerve: thin crayon handwriting, for everything else.
/// Both are bundled (Shared/Fonts, SIL Open Font License) and listed under UIAppFonts.
enum AppFont {
    static let marker = "GochiHand-Regular"
    static let hand = "Mynerve-Regular"

    static var isAvailable: Bool { UIFont(name: hand, size: 12) != nil }

    static func uiFont(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        let name = weight >= .semibold ? marker : hand
        let scaled = name == hand ? size * 1.1 : size * 1.08
        return UIFont(name: name, size: scaled) ?? .systemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    /// Handwriting for text. Semibold and up switch to the thick crayon so emphasis still reads.
    static func app(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if weight == .semibold || weight == .bold || weight == .heavy || weight == .black {
            return .marker(size * 1.04)
        }
        guard UIFont(name: AppFont.hand, size: size) != nil else { return .system(size: size, weight: weight) }
        return .custom(AppFont.hand, size: size * 1.1)
    }

    /// Thick crayon for headlines and big numbers.
    static func marker(_ size: CGFloat) -> Font {
        guard UIFont(name: AppFont.marker, size: size) != nil else { return .system(size: size, weight: .black) }
        return .custom(AppFont.marker, size: size * 1.08)
    }
}
