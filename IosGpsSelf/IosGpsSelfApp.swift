import SwiftUI

@main
struct IosGpsSelfApp: App {
    @StateObject private var controller = SpoofController()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(controller)
                .preferredColorScheme(.dark)
        }
    }
}
