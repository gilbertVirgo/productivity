import SwiftUI
import AuthenticationServices

struct SignInView: View {
    @Environment(PhoneSync.self) private var sync
    @State private var email = ""
    @State private var code = ""
    @State private var nonce = ""

    var body: some View {
        GeometryReader { geo in ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            DialFigure(text: "Stint", size: 176).accessibilityAddTraits(.isHeader)
            Text("Plan the day, then see where it went.").font(.stint(21, .semibold))
            Spacer(minLength: 24)
            if !sync.configured {
                Text("Sync not configured").foregroundStyle(Theme.soft)
            } else {
                form.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
        .padding(16)
        .frame(minHeight: geo.size.height, alignment: .top)
        }.scrollBounceBehavior(.basedOnSize) }
        .background(Theme.paper.ignoresSafeArea())
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            SignInWithAppleButton(.signIn) { req in
                nonce = AppleNonce.random()
                req.requestedScopes = [.email]
                req.nonce = AppleNonce.sha256(nonce)
            } onCompletion: { result in
                Task { await sync.signInWithApple(result, nonce: nonce) }
            }
            .frame(height: 52).clipShape(Rectangle())
            Text("Choose Share My Email to use the same account as your Mac.").font(.stint(15)).foregroundStyle(Theme.soft)
            VStack(spacing: 0) {
                Row("Email", opens: true) {
                    TextField("Email", text: $email, prompt: Text("you@example.com").foregroundStyle(Theme.soft))
                        .textContentType(.emailAddress).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(sync.state == .signingIn)
                }
                if sync.state == .signingIn {
                    Row("Code", bold: true) { TextField("Code", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad) }
                }
            }
            if let e = sync.lastError { Text(e).font(.stint(15)).foregroundStyle(Theme.error) }
            if sync.state == .signingIn {
                Button("Sign in") { Task { await sync.verify(email: email, code: code) } }
                    .buttonStyle(BlockStyle(filled: true, height: 52)).disabled(code.isEmpty)
                Button("Use a different email") { code = ""; sync.cancelSignIn() }.buttonStyle(WordStyle())
            } else {
                Button("Send code") { Task { await sync.sendCode(email: email) } }
                    .buttonStyle(BlockStyle(height: 52)).disabled(email.isEmpty)
            }
            #if DEBUG
            Text("Local dev: the code is in Mailpit at http://127.0.0.1:54324").font(.stint(13)).foregroundStyle(Theme.soft)
            #endif
        }
    }
}
