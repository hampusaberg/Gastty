import SwiftUI

@MainActor final class PIVTouchPrompt {
    var onChange: ((String?) -> Void)?
    private var attention: Int?
    weak var window: NSWindow?

    func show(_ device: String?) {
        guard let onChange else { return }
        if let attention {
            NSApp.cancelUserAttentionRequest(attention)
            self.attention = nil
        }
        onChange(device)
        if device != nil, let window, !NSApp.isActive || !window.isKeyWindow {
            attention = NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func close() {
        show(nil)
        onChange = nil
    }
}

extension PIVPolicy {
    @MainActor func signing(on device: String, prompt: PIVTouchPrompt?,
                            sign: () async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        guard expectsTouch, let prompt else { return try await sign() }
        prompt.show(device)
        defer { prompt.show(nil) }
        return try await sign()
    }
}

struct PIVTouchView: View {
    let device: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 44)).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text("Touch your YubiKey").font(.title2.bold())
            Text(device).foregroundStyle(.secondary).lineLimit(2)
            Text("Tap the gold contact when it blinks.")
            Button("Cancel", action: cancel).padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
    }
}

@MainActor final class PIVSigningTrace {
    private(set) var devices = [String: String]()
    private var authenticating = false
    private var signing = false

    init(cards: [KeyDevice], identities: [KeyIdentity?]) {
        for identity in identities.compactMap({ $0 }) where !identity.pinNever {
            guard let slot = identity.pivSlot, let card = cards.first(where: { card in
                card.slots.contains { !$0.unknown && $0.id == slot && $0.key == identity.key && $0.policy?.expectsTouch == true }
            }) else { continue }
            devices["SHA256:" + identity.key.fingerprint] = card.model
        }
    }

    func consume(_ lines: String, prompt: PIVTouchPrompt) {
        for line in lines.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("debug1: Sending command: ") {
                devices.removeAll()
                if signing { prompt.show(nil) }
                signing = false
                return
            }
            if line.hasPrefix("debug1: Authenticating to ") { authenticating = true }
            guard authenticating else { continue }
            if line.hasPrefix("Authenticated to ") { authenticating = false }
            if let fingerprint = KeyInstaller.signingFingerprint(line), let device = devices[String(fingerprint)] {
                signing = true
                prompt.show(device)
            } else if signing && (!authenticating || line.hasPrefix("debug3: send packet: type 50") ||
                                  line.contains("sign_and_send_pubkey: signing failed") || line.contains("C_Sign failed:") ||
                                  line.contains("C_Login failed:")) {
                signing = false
                prompt.show(nil)
            }
        }
    }
}
