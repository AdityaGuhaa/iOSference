import SwiftUI

@main
struct iOSferenceApp: App {
    @State private var app = AppModel()

    init() { LLM.prepare() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .tint(.primary)
                // These arrive while iOS still allows the GPU work in progress to finish.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in app.enteredBackground() }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in app.enteredForeground() }
                #if DEBUG
                .task { await DeviceCheck.runIfRequested(app) }
                #endif
        }
        // iOS wakes the app here when a download finishes in the background.
        .backgroundTask(.urlSession(ModelStore.sessionID)) { await app.models.finishBackgroundEvents() }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        ZStack {
            if app.stage == .chats {
                ChatListView().transition(.opacity.combined(with: .scale(scale: 1.03)))
            } else {
                WelcomeView().transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.smooth(duration: 0.45), value: app.stage == .chats)
        .alert("Something went wrong", isPresented: Binding(get: { app.errorText != nil }, set: { if !$0 { app.errorText = nil } })) {
            Button("OK") {}
        } message: {
            Text(app.errorText ?? "")
        }
    }
}
