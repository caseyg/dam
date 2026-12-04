import PlatformAppCore
import PlatformKit
import SwiftUI

struct SignInView: View {
    @Bindable var model: SignInModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                switch model.phase {
                case .approving(let authorization):
                    approving(authorization)
                default:
                    address
                }
                if let error = model.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Sign in")
            // The sign-in page opens as soon as there is one to open.
            .onChange(of: approvalURL) { _, url in
                if let url { openURL(url) }
            }
        }
    }

    private var approvalURL: URL? {
        if case .approving(let authorization) = model.phase { return authorization.approvalURL }
        return nil
    }

    @ViewBuilder private var address: some View {
        Section {
            TextField("agents.example.com", text: $model.hostText)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { model.signIn() }
        } header: {
            Text("Install address")
        } footer: {
            Text("The address you open in the browser to reach your agents.")
        }
        Section {
            Button {
                model.signIn()
            } label: {
                if case .contacting = model.phase {
                    ProgressView()
                } else {
                    Text("Continue")
                }
            }
            .disabled(model.hostText.isEmpty)
        }
        Section {
            Button("Try the demo") { model.tryDemo() }
        } footer: {
            Text("Look around with sample agents and threads. No account needed, and nothing leaves your phone.")
        }
    }

    @ViewBuilder private func approving(_ authorization: DeviceAuthorization) -> some View {
        Section {
            LabeledContent("Code") {
                Text(authorization.userCode)
                    .font(.title2.monospaced().weight(.semibold))
                    .textSelection(.enabled)
            }
            Button("Open sign-in page") { openURL(authorization.approvalURL) }
        } footer: {
            Text("Approve the sign-in in your browser, then come back. This page finishes on its own.")
        }
        Section {
            HStack {
                ProgressView()
                Text("Waiting for approval").foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel) { model.cancel() }
        }
    }
}
