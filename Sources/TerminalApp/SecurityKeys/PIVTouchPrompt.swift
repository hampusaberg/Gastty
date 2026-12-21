import SwiftUI

@MainActor final class PIVTouchPrompt {
    var onChange: ((String?) -> Void)?
    private var attention: Int?
    private var visible: String?
    private var device: String?
    private var enteringPIN = false
    private var delay: Task<Void, Never>?
    weak var window: NSWindow?

    func show(_ device: String?, waitingForPIN: Bool = false) {
        guard onChange != nil else { return }
        delay?.cancel()
        self.device = device
        guard !enteringPIN else { return }
        if waitingForPIN, let device {
            delay = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.display(device)
            }
        } else {
            display(device)
        }
    }

    func beginPIN() {
        enteringPIN = true
        delay?.cancel()
        display(nil)
    }

    func endPIN(submitted: Bool) {
        enteringPIN = false
        if submitted { display(device) } else { close() }
    }

    private func display(_ device: String?) {
        guard let onChange, visible != device else { return }
        visible = device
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
    func signing(on device: String, prompt: PIVTouchPrompt?, sign: () async throws -> Data) async throws -> Data {
        try Task.checkCancellation()
        guard expectsTouch, let prompt else { return try await sign() }
        await prompt.show(device)
        do {
            let signature = try await sign()
            await prompt.show(nil)
            return signature
        } catch {
            await prompt.show(nil)
            throw error
        }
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
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .padding(16)
    }
}

@MainActor final class PIVSigningTrace {
    private struct Hop {
        let fingerprint: String
        let device: String?
    }

    private var hops: [Hop]
    private var implicitJumps: Int
    private var authenticating = false
    private var signing = false
    var expectsTouch: Bool { hops.contains { $0.device != nil } }

    init(cards: [KeyDevice], identities: [KeyIdentity?], implicitJumps: Int = 0) {
        self.implicitJumps = implicitJumps
        hops = identities.compactMap { identity in
            guard let identity, identity.usesPIVProvider else { return nil }
            let card = identity.card(in: cards)
            let slot = card?.slots.first { $0.id == identity.pivSlot }
            return Hop(fingerprint: "SHA256:" + identity.key.fingerprint, device: slot?.policy?.expectsTouch == true ? card?.model : nil)
        }
    }

    func consume(_ lines: String, prompt: PIVTouchPrompt) {
        for line in lines.split(whereSeparator: \.isNewline) {
            guard let hop = hops.first else { return }
            if line.hasPrefix("debug1: Sending command: ") {
                hops.removeAll()
                if signing { prompt.show(nil) }
                signing = false
                return
            }
            if line.hasPrefix("Authenticated to ") {
                authenticating = false
                if implicitJumps > 0 { implicitJumps -= 1 } else { hops.removeFirst() }
                if signing { prompt.show(nil) }
                signing = false
                continue
            }
            if line.hasPrefix("debug1: Authenticating to ") { authenticating = true }
            guard authenticating, implicitJumps == 0 else { continue }
            if let fingerprint = KeyInstaller.signingFingerprint(line), fingerprint == hop.fingerprint, let device = hop.device {
                signing = true
                prompt.show(device, waitingForPIN: true)
            } else if signing && (line.hasPrefix("debug3: send packet: type 50") ||
                                  line.contains("sign_and_send_pubkey: signing failed") || line.contains("C_Sign failed:") ||
                                  line.contains("C_Login failed:")) {
                signing = false
                prompt.show(nil)
            }
        }
    }
}
