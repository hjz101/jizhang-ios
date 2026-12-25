import LocalAuthentication
import SwiftUI

struct BiometricLockOverlay: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    let onUnlocked: () -> Void

    @State private var authError: String?
    @State private var isAuthenticating = false

    var body: some View {
        let accent = environment.themeAccent.accentColor(for: colorScheme)

        ZStack {
            LiquidGlassBackground()

            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 78, height: 78)
                    .background(Circle().fill(accent.opacity(0.16)))

                VStack(spacing: 6) {
                    Text("记账已锁定")
                        .font(.title3.weight(.bold))
                    Text("已开启隐私保护，请验证面容、触控 ID 或设备密码后查看账本。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let authError {
                    Text(authError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                Button {
                    authenticate()
                } label: {
                    Label(isAuthenticating ? "正在验证…" : "立即解锁", systemImage: "faceid")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(accent))
                }
                .buttonStyle(.plain)
                .disabled(isAuthenticating)
            }
            .cardContainerStyle(padding: 24, cornerRadius: 28)
            .padding(.horizontal, 28)
        }
        .onAppear {
            authenticate()
        }
    }

    private func authenticate() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil

        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication

        guard context.canEvaluatePolicy(policy, error: &error) else {
            isAuthenticating = false
            authError = error?.localizedDescription ?? "当前设备未配置密码或生物识别，已自动放行。"
            onUnlocked()
            return
        }

        Task {
            do {
                let success = try await context.evaluatePolicy(
                    policy,
                    localizedReason: "验证身份以解锁您的本地账本"
                )
                isAuthenticating = false
                if success {
                    onUnlocked()
                } else {
                    authError = "验证未通过，请重试。"
                }
            } catch {
                isAuthenticating = false
                authError = error.localizedDescription
            }
        }
    }
}
