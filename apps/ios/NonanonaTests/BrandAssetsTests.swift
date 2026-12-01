import Testing
import UIKit

@testable import Nonanona

struct BrandAssetsTests {
  private static func image(_ art: PlaneFriend.Art, _ style: UIUserInterfaceStyle) -> UIImage? {
    UIImage(named: art.rawValue, in: .main, compatibleWith: UITraitCollection(userInterfaceStyle: style))
  }

  @Test func appDeclaresAppIconAsPrimaryIcon() throws {
    let icons = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
    let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
    #expect(primary["CFBundleIconName"] as? String == "AppIcon")
  }

  @Test(arguments: PlaneFriend.Art.allCases)
  func everyFriendIsBundledForBothAppearances(_ art: PlaneFriend.Art) {
    #expect(Self.image(art, .light) != nil)
    #expect(Self.image(art, .dark) != nil)
  }

  @Test func pageFriendSwitchesToOnSkyArtInDarkMode() throws {
    let light = try #require(Self.image(.page, .light)?.pngData())
    let dark = try #require(Self.image(.page, .dark)?.pngData())
    let onSky = try #require(Self.image(.onSky, .light)?.pngData())
    #expect(light != dark)
    #expect(dark == onSky)
  }
}
