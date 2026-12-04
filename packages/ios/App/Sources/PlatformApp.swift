import PlatformAppCore
import PlatformKit
import SwiftUI

@main
struct PlatformApp: App {
    @State private var signIn = SignInModel(store: KeychainTokenStore(), cache: LocalCache.standard())

    var body: some Scene {
        WindowGroup {
            RootView(signIn: signIn)
                .task { await signIn.restore() }
        }
    }
}

struct RootView: View {
    let signIn: SignInModel

    var body: some View {
        switch signIn.phase {
        case .restoring:
            ProgressView()
        case .signedOut, .contacting, .approving:
            SignInView(model: signIn)
        case .signedIn(let workspace):
            AgentShell(workspace: workspace, signOut: { Task { await signIn.signOut() } })
                .onChange(of: workspace.signedOut) { _, ended in
                    if ended { Task { await signIn.signOut() } }
                }
        }
    }
}
