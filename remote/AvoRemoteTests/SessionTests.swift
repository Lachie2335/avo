import Testing
import Foundation
@testable import AvoRemote

@Test func fitLetterboxedScreen() {
    let map = ScreenGeometry(pixels: CGSize(width: 408, height: 892), bounds: CGRect(x: 0, y: 0, width: 600, height: 446))
    #expect(map.image.minX == 198)
    #expect(map.convert(CGPoint(x: 300, y: 223)) == CGPoint(x: 203.5, y: 445.5))
    #expect(map.convert(CGPoint(x: 600, y: 446)) == CGPoint(x: 407, y: 891))
}

@MainActor @Test func powerStates() {
    #expect(Session.description("stopped") == "Android is off")
    #expect(Session.description("phoneModeOff").contains("Phone Mode"))
}
