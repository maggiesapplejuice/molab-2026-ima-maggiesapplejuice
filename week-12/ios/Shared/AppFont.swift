import SwiftUI
import UIKit

/// Chud's typefaces, in one place: Permanent Marker for headlines and big numbers,
/// Patrick Hand for everything else. Both are bundled (Shared/Fonts) and listed under UIAppFonts.
/// To try another font (e.g. Tattoo Scratch), drop the file in Shared/Fonts, add it to UIAppFonts,
/// and change the names below.
enum AppFont {
    static let marker = "PermanentMarker-Regular"
    static let hand = "PatrickHand-Regular"

    static var isAvailable: Bool { UIFont(name: hand, size: 12) != nil }

    static func uiFont(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        let name = weight >= .heavy ? marker : hand
        let scaled = name == hand ? size * 1.12 : size
        return UIFont(name: name, size: scaled) ?? .systemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    /// Handwriting for text. Patrick Hand runs small, so it's scaled up a touch.
    static func app(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if weight == .heavy || weight == .black { return .marker(size) }
        guard UIFont(name: AppFont.hand, size: size) != nil else { return .system(size: size, weight: weight) }
        return .custom(AppFont.hand, size: size * 1.12)
    }

    /// Thick marker for headlines and big numbers.
    static func marker(_ size: CGFloat) -> Font {
        guard UIFont(name: AppFont.marker, size: size) != nil else { return .system(size: size, weight: .black) }
        return .custom(AppFont.marker, size: size)
    }
}
