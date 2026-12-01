import SwiftUI
import AuthenticationServices
import HVACMindCore

/// Sign in with Apple, account status and sign-out.
struct AccountView: View {
    @Environment(AppDependencies.self) private var deps
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let account = deps.account
        Form {
            if !account.isConfigured {
                Section {
                    Text("This build is the offline prototype. Replies come from a local mock and nothing leaves your device.")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Account")
                }
            } else if account.isSignedIn {
                Section {
                    LabeledContent("Signed in with", value: "Apple")
                    if let email = account.email { LabeledContent("Email", value: email) }
                } header: {
                    Text("Account")
                } footer: {
                    Text("Your conversations sync to your HVACMind account so you can continue on another device.")
                }
                Section {
                    Button("Sign out", role: .destructive) {
                        Task { await account.signOut() }
                    }
                    .disabled(account.isWorking)
                } footer: {
                    Text("Signing out keeps the conversations already on this device.")
                }
            } else {
                Section {
                    SignInWithAppleButton(.signIn) { request in
                        account.prepare(request)
                    } onCompletion: { result in
                        Task { await account.complete(result) }
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(height: 48)
                    .disabled(account.isWorking)
                    .accessibilityIdentifier("signInWithApple")
                } header: {
                    Text("Sign in")
                } footer: {
                    Text("Sign in to get answers from HVACMind AI and keep your conversations across devices. You can hide your email from us with Apple's relay.")
                }
            }
            if let error = account.errorMessage {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
    }
}
