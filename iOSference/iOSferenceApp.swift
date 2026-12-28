import SwiftUI

@main
struct iOSferenceApp: App {
    @State private var chat = ChatModel()

    var body: some Scene {
        WindowGroup {
            ChatView(chat: chat)
                .task {
                    await chat.loadModel()
                    if CommandLine.arguments.contains("--bench") { await chat.runBenchmark() }
                }
        }
    }
}
