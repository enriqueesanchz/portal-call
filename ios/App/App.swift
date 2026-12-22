import SwiftUI

@main
struct PortalCallApp: App {
    @StateObject private var calls = Calls()

    var body: some Scene {
        WindowGroup {
            ContentView(calls: calls)
                .preferredColorScheme(.dark)
                .onOpenURL { calls.open($0) }
                #if DEBUG
                .onAppear { calls.runTest() }
                #endif
        }
    }
}
