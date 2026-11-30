import Foundation
import Testing
@testable import Turnbell

@Test @MainActor func settingsRecoversFromAnUnpluggedDisplayAndPreservesReachableWindows() throws {
    let laptop = CGRect(x: 0, y: 0, width: 1400, height: 900)
    let external = CGRect(x: -1800, y: 0, width: 1800, height: 1000)
    let frame = CGRect(x: -1400, y: 160, width: 470, height: 540)
    #expect(ConnectionsController.recoveredFrame(frame, screens: [laptop, external], preferred: laptop) == nil)
    let recovered = try #require(ConnectionsController.recoveredFrame(frame, screens: [laptop], preferred: laptop))
    #expect(recovered.size == frame.size && laptop.contains(recovered))
    #expect(ConnectionsController.recoveredFrame(recovered, screens: [laptop], preferred: laptop) == nil)
    #expect(ConnectionsController.recoveredFrame(frame, screens: [], preferred: nil) == nil)
}
