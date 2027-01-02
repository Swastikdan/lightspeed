import SwiftUI

// Shared colors and type. The Android app, Windows app and website use the same values.
extension Color {
  static let accent = Color(red: 0.012, green: 0.537, blue: 1)  // #0389FF
  static let usb = Color(red: 0.043, green: 0.357, blue: 0.941)  // #0B5BF0
  static let wifi = Color(red: 0.078, green: 0.718, blue: 0.910)  // #14B7E8
}

// Schibsted Grotesk ships in Resources/Fonts. Names in other scripts, and builds without
// the bundle such as the tests, fall back to the system font.
enum Typeface: String {
  case regular = "SchibstedGrotesk-Regular"
  case medium = "SchibstedGrotesk-Medium"
  case semibold = "SchibstedGrotesk-SemiBold"
  case bold = "SchibstedGrotesk-Bold"
}
extension Font {
  static func app(_ size: CGFloat, _ face: Typeface = .regular) -> Font {
    .custom(face.rawValue, size: size, relativeTo: .body)
  }
}
extension NSFont {
  static func app(_ size: CGFloat, _ face: Typeface = .regular) -> NSFont {
    if let font = NSFont(name: face.rawValue, size: size) { return font }
    let weight: NSFont.Weight =
      switch face {
      case .regular: .regular
      case .medium: .medium
      case .semibold: .semibold
      case .bold: .bold
      }
    return .systemFont(ofSize: size, weight: weight)
  }
  // Fixed-width digits stop a changing percentage from moving its neighbors. Use them only
  // for whole numbers. They also widen the decimal point, so 1.1 would read as “1 . 1”.
  static func appDigits(_ size: CGFloat, _ face: Typeface = .regular) -> NSFont {
    let base = NSFont.app(size, face)
    let descriptor = base.fontDescriptor.addingAttributes([
      .featureSettings: [
        [
          NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
          NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]
      ]
    ])
    return NSFont(descriptor: descriptor, size: size) ?? base
  }
}
