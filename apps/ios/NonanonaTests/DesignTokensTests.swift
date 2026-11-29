import SwiftUI
import Testing

@testable import Nonanona

struct DesignTokensTests {
  @Test(arguments: [(ColorScheme.light, Float(0.42)), (.dark, 0.6)])
  func scrimResolvesForTheAppearance(scheme: ColorScheme, opacity: Float) {
    var environment = EnvironmentValues()
    environment.colorScheme = scheme
    let resolved = DesignTokens.Colors.scrim.resolve(in: environment)
    #expect(abs(resolved.opacity - opacity) < 0.0001)
  }
}
