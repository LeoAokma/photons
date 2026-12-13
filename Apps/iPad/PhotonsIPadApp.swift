import SwiftUI
import PhotonsMobile
@main
struct PhotonsIPadApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // Hosted unit tests must install their own StoreKit session before the first query.
            // UI tests run the real app in a separate process.
            if NSClassFromString("XCTestCase") != nil { Color.clear }
            else { MobileWorkspaceView() }
            #else
            MobileWorkspaceView()
            #endif
        }
    }
}
