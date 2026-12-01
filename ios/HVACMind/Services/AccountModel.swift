import Foundation
import AuthenticationServices
import CryptoKit
import HVACMindCore

/// Sign in with Apple → Supabase Auth. Holds only display state; tokens live in the Keychain
/// via `AuthSessionManager`.
@MainActor
@Observable
final class AccountModel {
    private let manager: AuthSessionManager?
    private(set) var userID: String?
    private(set) var email: String?
    private(set) var isWorking = false
    var errorMessage: String?
    private var currentNonce: String?

    init(manager: AuthSessionManager?) {
        self.manager = manager
        if manager != nil {
            Task { await self.reload() }
        }
    }

    /// False when the app was built without backend settings (then it runs with the mock provider).
    var isConfigured: Bool { manager != nil }
    var isSignedIn: Bool { userID != nil }

    func reload() async {
        let session = await manager?.currentSession
        userID = session?.userID
        email = session?.email
    }

    /// Configures the Apple request with a one-time nonce (Apple gets its SHA-256; Supabase gets the raw value).
    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        let nonce = Self.randomNonce()
        currentNonce = nonce
        request.requestedScopes = [.email]
        request.nonce = Self.sha256(nonce)
    }

    func complete(_ result: Result<ASAuthorization, Error>) async {
        errorMessage = nil
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled { errorMessage = "Sign in with Apple failed. Please try again." }
        case .success(let authorization):
            guard let manager,
                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8),
                  let nonce = currentNonce else {
                errorMessage = "Sign in with Apple did not return a usable credential."
                return
            }
            isWorking = true
            defer { isWorking = false }
            do {
                let session = try await manager.signInWithApple(idToken: idToken, nonce: nonce)
                userID = session.userID
                email = session.email
            } catch {
                errorMessage = error.localizedDescription
            }
            currentNonce = nil
        }
    }

    func signOut() async {
        guard let manager else { return }
        isWorking = true
        await manager.signOut()
        isWorking = false
        userID = nil
        email = nil
    }

    static func randomNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset[Int(generator.next(upperBound: UInt32(charset.count)))] })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
