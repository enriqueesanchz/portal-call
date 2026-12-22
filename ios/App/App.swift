import SwiftUI

@main
struct PortalCallApp: App {
    @StateObject private var calls = Calls()
    @Environment(\.scenePhase) private var scene

    var body: some Scene {
        WindowGroup {
            ContentView(calls: calls)
                .preferredColorScheme(.dark)
                .onOpenURL { calls.open($0) }
                .onChange(of: scene) { calls.visible = $0 != .background }
                #if DEBUG
                .onAppear { calls.runTest() }
                #endif
        }
    }
}
