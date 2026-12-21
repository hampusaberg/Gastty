import Foundation
import CryptoKit
import CryptoTokenKit
import XCTest
import YubiKit

private final class FakeCard: PIVCommands, FIDOCommands, DiscoverableCredentials {
    var log = [String]()
    var slot = CardSlot(slot: .authentication)
    var objects = [Data: Data]()
    var interrupt = false
    var cancelDuringSignature = false
    var failAuth = false
    var unreadableCHUID = false
    var interruptCHUID = false
    var corruptCHUID = false
    let signer = P256.Signing.PrivateKey()
    func inspect(_ slot: PIV.Slot) async -> CardSlot {
        log.append("inspect \(slot.rawValue)")
        return self.slot
    }
    func create(_ request: PIVRequest) async throws -> PublicKey {
        log.append("create \(request.slot.rawValue) \(request.type.rawValue)")
        slot.policy = request.policy
        slot.generated = true
        let key = PublicKey.ec(EC.PublicKey(x963: signer.publicKey.x963Representation, curve: .secp256r1)!)
        self.slot.publicKey = key
        return key
    }
    func signature(_ data: Data, _ slot: PIV.Slot, _ type: Enrollment) async throws -> Data {
        log.append("sign \(slot.rawValue)")
        if interrupt { throw CancellationError() }
        if cancelDuringSignature { withUnsafeCurrentTask { $0?.cancel() } }
        return try signer.signature(for: data).derRepresentation
    }
    func store(_ cert: X509Cert, _ slot: PIV.Slot) async throws {
        log.append("store \(slot.rawValue)")
        self.slot.certificate = cert
    }
    func changePin(from: String, to: String) async throws { log.append("pin \(from) \(to)") }
    func changePuk(from: String, to: String) async throws { log.append("puk \(from) \(to)") }
    func reset() async throws { log.append("reset") }
    func authenticate(with: Data) async throws {
        log.append("auth \(with.count)")
        if failAuth { throw KeyFailure("Denied") }
    }
    func checkPIN(_ pin: String) async throws { log.append("verify \(pin)") }
    func object(_ id: Data) async throws -> Data? {
        log.append("read")
        if id == PIV.ObjectId.chuid && unreadableCHUID { throw KeyFailure("Read failed") }
        return objects[id]
    }
    func putObject(_ data: Data, objectId: Data) async throws {
        log.append("write \(objectId.last!) \(data.count)")
        if objectId == PIV.ObjectId.chuid && interruptCHUID { throw CancellationError() }
        objects[objectId] = corruptCHUID && objectId == PIV.ObjectId.chuid ? Data([0]) : data
    }
    func managementType() async throws -> PIV.ManagementKeyType { log.append("type"); return .aes192 }
    func setManagementKey(_ data: Data, type: PIV.ManagementKeyType, requiresTouch: Bool) async throws {
        XCTAssertEqual(objects[PIV.ObjectId.pivmanProtected]?.suffix(24), data)
        log.append("rotate \(type) \(requiresTouch)")
    }
    func setCode(_ pin: String) async throws { log.append("set \(pin)") }
    func changeCode(_ old: String, _ new: String) async throws { log.append("change \(old) \(new)") }
    func erase() async throws { log.append("erase") }
    func credentials(_ pin: String) async throws -> DiscoverableCredentials { log.append("unlock \(pin)"); return self }
    func all() async throws -> [Resident] { log.append("list"); return [] }
    func remove(_ id: Data) async throws { log.append("delete \(id.first!)") }
}

final class SecurityKeyTests: XCTestCase {
    private var device = KeyDevice(model: "fake", serial: "42", firmware: "5.7.1", apps: ["PIV", "FIDO2"],
                                   pinAttemptsRemaining: 2, pukAttemptsRemaining: 3, managementKeyState: .factory,
                                   slots: [PIV.Slot.authentication,.signature,.keyManagement,.cardAuth].map { CardSlot(slot: $0) })

    func testPIVOperations() async throws {
        let card = FakeCard()
        for action in [DeviceAction.pin, .puk, .management, .resetPIV] {
            try await device.update(card, action, "before", "after", "")
        }
        XCTAssertEqual(card.log, ["pin before after", "puk before after", "auth 24", "verify before",
                                  "read", "type", "write 9 28", "read", "write 0 5", "rotate aes192 false", "reset"])
        device.managementKeyState = .custom(24)
        card.log = []
        card.failAuth = true
        do {
            try await device.update(card, .generate(PIVRequest()), "before", "", String(repeating: "a1", count: 24))
            XCTFail()
        } catch { XCTAssertEqual(card.log, ["auth 24"]) }
    }

    func testProtectedGenerationAndCertificate() async throws {
        let card = FakeCard()
        device.managementKeyState = .protected
        card.objects[PIV.ObjectId.pivmanProtected] = Data([0x88, 26, 0x89, 24]) + Data(repeating: 7, count: 24)
        XCTAssertTrue(device.canResetPIV)
        XCTAssertFalse(device.canGenerate(PIVRequest(slot: .signature), in: device.slots[1]))
        XCTAssertTrue(device.canGenerate(PIVRequest(type: .ecc, provider: .yubico), in: device.slots[0]))
        try await device.update(card, .generate(PIVRequest(type: .ecc, provider: .yubico)), "fixture", "", "")
        XCTAssertEqual(card.log, ["verify fixture", "read", "auth 24", "inspect 154", "read", "create 154 P-256",
                                  "sign 154", "inspect 154", "read", "write 2 59", "read", "store 154", "inspect 154"])
        let cert = try XCTUnwrap(card.slot.certificate)
        try checkSignature(cert, algorithm: .ecdsaSignatureMessageX962SHA256)
        device.slots[0].certificate = cert
        XCTAssertFalse(device.canResetPIV)
        device.slots[0].certificate = nil
        device.slots[0].unknown = true
        XCTAssertFalse(device.canResetPIV)
        XCTAssertFalse(device.canGenerate(PIVRequest(type: .ecc, provider: .yubico), in: device.slots[0]))
    }

    private func signedParts(_ cert: X509Cert) throws -> (SecCertificate, Data, Data) {
        let parsed = try XCTUnwrap(SecCertificateCreateWithData(nil, cert.der as CFData))
        let der = SecCertificateCopyData(parsed) as Data
        let outer = try XCTUnwrap(TKBERTLVRecord.sequenceOfRecords(from: der)?.first)
        let fields = try XCTUnwrap(TKBERTLVRecord.sequenceOfRecords(from: outer.value))
        guard fields.count == 3, fields[2].tag == 3, fields[2].value.first == 0 else {
            throw KeyFailure("Malformed certificate signature")
        }
        return (parsed, fields[0].data, Data(fields[2].value.dropFirst()))
    }

    private func checkSignature(_ cert: X509Cert, algorithm: SecKeyAlgorithm) throws {
        let (parsed, signed, signature) = try signedParts(cert)
        let key = try XCTUnwrap(SecCertificateCopyKey(parsed))
        XCTAssertTrue(SecKeyVerifySignature(key, algorithm, signed as CFData, signature as CFData, nil))
    }

    func testFIDOOperations() async throws {
        let card = FakeCard()
        device.fidoPINState = .unset
        _ = try await device.update(card, .fidoPIN, "", "first")
        device.fidoPINState = .set(2)
        for action in [DeviceAction.fidoPIN, .list, .delete(.init(id: Data([17]), name: "test")), .resetFIDO] {
            _ = try await device.update(card, action, "first", "second")
        }
        XCTAssertEqual(card.log, ["set first", "change first second", "unlock first", "list", "unlock first", "delete 17", "erase"])
    }

    func testLateSignatureAfterCancellationNeverWritesCertificate() async throws {
        let card = FakeCard()
        card.cancelDuringSignature = true
        device.managementKeyState = .protected
        let request = PIVRequest(type: .ecc, provider: .yubico)
        let task = Task { [device] in
            let suite = UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            do {
                try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
                XCTFail()
            } catch is CancellationError {}
            XCTAssertEqual(card.log, ["inspect 154", "read", "create 154 P-256", "sign 154"])
            XCTAssertTrue(device.isPending(card.slot, defaults: defaults))
            XCTAssertNil(card.slot.certificate)
        }
        try await task.value
    }

    func testNoOverwriteAndResume() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let card = FakeCard()
        device.managementKeyState = .protected
        var request = PIVRequest(type: .ecc, provider: .yubico)
        card.interrupt = true
        do { try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults); XCTFail() }
        catch is CancellationError {}
        XCTAssertEqual(card.log, ["inspect 154", "read", "create 154 P-256", "sign 154"])
        card.log = []
        card.interrupt = false
        request.operation = .finish
        request.provider = .apple
        XCTAssertTrue(device.canGenerate(request, in: card.slot, defaults: defaults))
        try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
        XCTAssertEqual(card.log, ["inspect 154", "read", "sign 154", "inspect 154", "read", "write 2 59", "read",
                                  "store 154", "inspect 154"])
        for slot in [card.slot, CardSlot(slot: .signature), CardSlot(slot: .authentication, unknown: true),
                     CardSlot(slot: .authentication, publicKey: card.slot.publicKey)] {
            card.log = []
            card.slot = slot
            do { try await device.provision(slot, request: PIVRequest(slot: slot.slot), card: card, pin: "fixture", defaults: defaults); XCTFail() }
            catch { XCTAssertEqual(card.log, ["inspect \(slot.slot.rawValue)"]) }
        }
    }

    func testRSAAndEdCertificates() async throws {
        let rsa = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let testBytes = SecKeyCopyExternalRepresentation(rsa, nil)! as Data
        let publicKey = PublicKey.rsa(RSA.PrivateKey(pkcs1: testBytes)!.publicKey)
        let rsaCert = try await Enrollment.rsa.certificate(key: publicKey) {
            SecKeyCreateSignature(rsa, .rsaSignatureMessagePKCS1v15SHA256, $0 as CFData, nil)! as Data
        }
        XCTAssertEqual(rsaCert.publicKey, publicKey)
        try checkSignature(rsaCert, algorithm: .rsaSignatureMessagePKCS1v15SHA256)
        XCTAssertEqual(SSHPublicKey(publicKey)?.ec2Compatible, true)
        let ed = Curve25519.Signing.PrivateKey()
        let edKey = PublicKey.ed25519(Ed25519.PublicKey(keyData: ed.publicKey.rawRepresentation)!)
        let edCert = try await Enrollment.ed.certificate(key: edKey) { try ed.signature(for: $0) }
        XCTAssertEqual(edCert.publicKey, edKey)
        let (_, signed, signature) = try signedParts(edCert)
        XCTAssertTrue(ed.publicKey.isValidSignature(signature, for: signed))
    }

    func testBlockedAndChangedDevice() {
        var other = device
        other.pinAttemptsRemaining = 1
        XCTAssertFalse(other.validSnapshot(device, for: .pin))
        other.pinAttemptsRemaining = 0
        XCTAssertFalse(DeviceAction.pin.valid(other, current: "123456", new: "654321"))
        XCTAssertFalse(DeviceAction.puk.valid(device, current: "123456", new: "123456"))
        XCTAssertFalse(DeviceAction.pin.valid(device, current: "123456", new: "123"))
    }

    func testFinalAuthenticationAfterProxyJump() throws {
        let key = try XCTUnwrap(SSHPublicKey(.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)))
        let target = try InstallTarget(user: "tester", host: "target", port: 22, jump: "jump")
        let other = "oNfs3m22iJqWp8hyfYii9OB94TQe2/K6IJD/AZfzrDA"
        func trace(_ jump: String, _ destination: String) -> String {
            """
            debug1: Authenticating to 127.0.0.1:61735 as 'tester'
            debug1: Server accepts key: /fixture/jump ED25519 SHA256:\(jump) explicit
            debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:\(jump)
            Authenticated to 127.0.0.1 ([127.0.0.1]:61735) using "publickey".
            debug1: Authenticating to target:22 as 'tester'
            debug1: Server accepts key: /fixture/target ED25519 SHA256:\(destination) explicit
            debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:\(destination)
            Authenticated to target (via proxy) using "publickey".
            """
        }
        let success = trace(other, key.fingerprint)
        XCTAssertTrue(KeyInstaller.authenticated(success, key, target: target))
        XCTAssertFalse(KeyInstaller.authenticated(trace(key.fingerprint, other), key, target: target))
        for bad in [success.replacingOccurrences(of: "to target (", with: "to elsewhere ("),
                    success.replacingOccurrences(of: "\"publickey\"", with: "\"password\""),
                    success + "\nAuthenticated to target (via proxy) using \"publickey\"."] {
            XCTAssertFalse(KeyInstaller.authenticated(bad, key, target: target))
        }
    }

    @MainActor func testSessionAndPasswordIsolation() throws {
        let publicKey = SSHPublicKey(.ed25519(Ed25519.PublicKey(keyData: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)!))!
        let identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("demo.pub"), key: publicKey)
        var target = SavedConnection(name: "", host: "alias", user: "me")
        target.compatibility = .install
        target.securityKeyID = identity.id
        target.credentialID = UUID()
        let command = target.command(jump: nil, identities: [identity])
        XCTAssertTrue(command.contains("PKCS11Provider=" + KeyTools.appleProvider))
        XCTAssertTrue(command.contains("ControlPath=none"))
        XCTAssertFalse(command.contains("PreferredAuthentications=publickey"))
        let verify = KeyInstaller.verify(try InstallTarget(address: "me@alias"), ssh: "ssh", identity: identity.authentication.args)
        XCTAssertTrue(verify.contains("PreferredAuthentications=publickey"))
        XCTAssertTrue(verify.contains("KbdInteractiveAuthentication=no"))
        XCTAssertFalse(command.contains("'-F'"))
        XCTAssertEqual(try JSONDecoder().decode(SavedConnection.self, from: JSONEncoder().encode(target)), target)
        let hop = target
        XCTAssertNil(CredentialStore.promptSession(for: target, window: nil,
            account: { _ in XCTFail(); return nil }))
        target.securityKeyID = nil
        target.jumphostConnectionID = hop.id
        XCTAssertTrue(target.command(jump: hop, identities: [identity]).contains("ProxyCommand="))
        XCTAssertNil(CredentialStore.promptSession(for: target, window: nil, lookup: { _ in hop },
            account: { _ in XCTFail(); return nil }))
        target.jumphostConnectionID = nil
        target.jumpHost = "::1"
        target.jumpUser = "jump"
        XCTAssertEqual(try target.jumpArguments(nil, identities: []), ["-J","jump@[::1]"])
        target.jumpUser = ""
        XCTAssertEqual(try target.jumpArguments(nil, identities: []), [])
    }

    func testRunnerDrainsBothPipesAndWaitsForExitAfterEOF() async throws {
        let input = String(repeating: "abc", count: 100_000)
        let result = try await KeyCommandRunner().run("/bin/sh", ["-c", "cat; printf err >&2; exec 1>&- 2>&-; sleep 0.05; exit 7"],
                                                      input: input)
        XCTAssertEqual(result.status, 7)
        XCTAssertEqual(result.output, input)
        XCTAssertEqual(result.error, "err")
    }

    @MainActor func testRunnerPreservesMalformedOutputAndReportsCompleteLinesOnMain() async throws {
        var lines = ""
        let runner = KeyCommandRunner(onErrorLines: { text in
            XCTAssertTrue(Thread.isMainThread)
            lines += text
        })
        let result = try await runner.run("/bin/sh", ["-c", #"printf 'a\377b\npartial' >&2"#])
        XCTAssertEqual(lines, "a\u{FFFD}b\n")
        XCTAssertEqual(result.error, lines + "partial")
    }

    func testRunnerEnforcesOutputLimit() async throws {
        do {
            _ = try await KeyCommandRunner().run("/usr/bin/yes", [])
            XCTFail()
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("exceeded"))
        }
    }

    func testProcessSafety() async throws {
        let result = try await KeyCommandRunner().run("/bin/sh", ["-c", "exec 0<&-; echo out; echo err >&2"], input: String(repeating: "a", count: 200000))
        XCTAssertEqual(result.output, "out\n")
        XCTAssertEqual(result.error, "err\n")
        do { _ = try await KeyCommandRunner().run("/bin/sleep", ["5"], timeout: 0.1); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
    }
}

private actor FakeProvider: SecurityKeyProvider {
    let devices: [KeyDevice]
    var history = [DeviceAction]()
    init(_ devices: [KeyDevice]) { self.devices = devices }
    func listDevices() async throws -> [KeyDevice] { devices }
    func perform(_ action: DeviceAction, on device: KeyDevice, input: KeyInput, touch: PIVTouchPrompt?) async throws -> [Resident] {
        history.append(action)
        throw KeyFailure("Rejected")
    }
}

extension SecurityKeyTests {
    @MainActor func testDeviceChoiceAndNoRetry() async throws {
        let other = KeyDevice(model: "second", serial: "43", firmware: "5.7.1", apps: ["FIDO2"])
        let backend = FakeProvider([device, other])
        let model = SecurityKeysModel(provider: backend, availability: { _ in [] })
        model.refresh()
        while model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(model.devices.count, 2)
        XCTAssertNil(model.device)
        model.chosen = device.serial
        model.change(.pin, device: device, current: "123456", new: "654321")
        while model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        let history = await backend.history
        XCTAssertEqual(history, [.pin])
        XCTAssertNil(model.device)
        XCTAssertEqual(model.message, "Rejected")
    }

    @MainActor func testSSHRefreshUsesParticipatingIdentitiesWithEmptyOrStaleCache() async throws {
        let key = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        device.slots[0].publicKey = key
        device.slots[0].policy = PIVPolicy()
        var identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-example.pub"), key: try XCTUnwrap(SSHPublicKey(key)))
        let model = SecurityKeysModel(provider: FakeProvider([device]))
        let destination = try await model.sshCards(destination: identity, jump: nil)
        XCTAssertEqual(identity.card(in: destination)?.pinAttemptsRemaining, 2)
        model.devices = [KeyDevice(model: "stale", serial: "43", firmware: "", apps: [])]
        let jump = try await model.sshCards(destination: nil, jump: identity)
        XCTAssertTrue(PIVSigningTrace(cards: jump, identities: [identity]).expectsTouch)
        identity.pinNever = true
        let agentOnly = try await model.sshCards(destination: identity, jump: identity)
        XCTAssertTrue(agentOnly.isEmpty)
        let ordinary = try await model.sshCards(destination: nil, jump: nil)
        XCTAssertTrue(ordinary.isEmpty)
    }

    @MainActor func testCancellationKillsProxyEvenAfterLeaderExits() async throws {
        var pids = [pid_t]()
        let runner = KeyCommandRunner { lines in
            pids = lines.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        }
        let script = """
        trap '' TERM
        /bin/sleep 15 &
        echo "$$ $!" >&2
        exit 0
        """
        let task = Task { try await runner.run("/bin/bash", ["-c", script]) }
        defer { task.cancel() }
        let deadline = Date().addingTimeInterval(3)
        while pids.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let group = try XCTUnwrap(pids.first)
        XCTAssertEqual(pids.count, 2)
        XCTAssertEqual(getpgid(try XCTUnwrap(pids.last)), group)
        XCTAssertNotEqual(group, getpgrp())
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        func gone() -> Bool {
            guard kill(-group, 0) == -1, errno == ESRCH || errno == EPERM else { return false }
            return pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH }
        }
        let timeout = Date().addingTimeInterval(2)
        while !gone() && Date() < timeout { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(gone())
    }

    func testProcessCancellation() async throws {
        let task = Task { try await KeyCommandRunner().run("/bin/sleep", ["10"]) }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }
}

extension SecurityKeyTests {
    func testGenerationBlockerFollowsSetupOrder() {
        let slot = device.slots[0]
        func check(_ message: String) {
            for operation in [PIVRequest.Operation.create, .replace, .finish] {
                let request = PIVRequest(operation: operation)
                XCTAssertEqual(device.generationBlocker(request, in: slot), message)
                XCTAssertFalse(device.canGenerate(request, in: slot))
            }
        }
        device.isDefaultPIN = true
        device.isDefaultPUK = true
        device.pinAttemptsRemaining = 0
        check("The PIV PIN is blocked. Check your recovery options.")
        device.pinAttemptsRemaining = 3
        check("Change the factory PIV PIN first (step 1).")
        device.isDefaultPIN = false
        check("Change the factory PUK first (step 1).")
        device.isDefaultPUK = false
        device.fidoPINState = .set(8)
        check("Protect the management key first (step 1).")
        device.managementKeyState = .protected
        XCTAssertNil(device.generationBlocker(PIVRequest(), in: slot))
        XCTAssertTrue(device.canGenerate(PIVRequest(), in: slot))
    }

    func testGenerationBlockerChecksProviderSlotAndPolicy() {
        device.managementKeyState = .custom(24)
        let slot = device.slots[0]
        let yubico = PIVRequest(type: .ecc, provider: .yubico)
        XCTAssertNil(device.generationBlocker(yubico, in: slot))
        XCTAssertFalse(device.canGenerate(yubico, in: slot, hasYubico: false))
        XCTAssertTrue(device.generationBlocker(yubico, in: slot, hasYubico: false)?.contains("Install Yubico") == true)
        XCTAssertTrue(device.generationBlocker(PIVRequest(type: .ecc), in: slot)?.contains("Select Yubico") == true)
        XCTAssertTrue(device.generationBlocker(PIVRequest(type: .ecc), in: slot, hasYubico: false)?.contains("Install Yubico") == true)
        XCTAssertTrue(device.generationBlocker(PIVRequest(operation: .replace), in: slot)?.contains("empty") == true)
        XCTAssertTrue(device.generationBlocker(PIVRequest(operation: .finish), in: slot)?.contains("unfinished") == true)
        var occupied = slot
        occupied.publicKey = .ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        XCTAssertTrue(device.generationBlocker(PIVRequest(), in: occupied)?.contains("isn’t empty") == true)
        XCTAssertNil(device.generationBlocker(PIVRequest(operation: .replace), in: occupied))
        device.pivFIPS = true
        let noPIN = PIVRequest(policy: PIVPolicy(pin: .never))
        XCTAssertTrue(device.generationBlocker(noPIN, in: slot)?.contains("FIPS") == true)
    }

    func testProviderSlotsAndPolicy() {
        device.managementKeyState = .protected
        XCTAssertEqual(PIVRequest().slot, .authentication)
        XCTAssertEqual(PIVProvider.apple.slots, [.authentication, .keyManagement, .cardAuth])
        for slot in device.slots {
            var request = PIVRequest(slot: slot.slot)
            XCTAssertEqual(device.canGenerate(request, in: slot), slot.slot != .signature)
            request.policy.pin = .always
            XCTAssertFalse(device.canGenerate(request, in: slot))
            request.provider = .yubico
            XCTAssertTrue(device.canGenerate(request, in: slot))
            request.operation = .replace
            XCTAssertFalse(device.canGenerate(request, in: slot))
        }
    }

    func testAppleCannotCreateOrReplaceWithUnsupportedKeys() async throws {
        device.managementKeyState = .protected
        let card = FakeCard()
        let key = PublicKey.ec(EC.PublicKey(x963: card.signer.publicKey.x963Representation, curve: .secp256r1)!)
        let occupied = CardSlot(slot: .authentication, publicKey: key)
        for var request in [PIVRequest(type: .ecc), PIVRequest(type: .ed), PIVRequest(policy: PIVPolicy(pin: .matchAlways))] {
            XCTAssertFalse(request.provider.supports(request.slot, type: request.type, policy: request.policy))
            XCTAssertFalse(device.canGenerate(request, in: device.slots[0]))
            request.operation = .replace
            XCTAssertFalse(device.canGenerate(request, in: occupied))
            card.slot = occupied
            do {
                try await device.provision(occupied, request: request, card: card, pin: "fixture", defaults: .standard)
                XCTFail()
            } catch { XCTAssertEqual(card.log, ["inspect 154"]) }
            card.log = []
        }
        for slot in device.slots {
            let request = PIVRequest(slot: slot.slot, provider: .yubico, operation: .replace)
            XCTAssertEqual(device.canGenerate(request, in: CardSlot(slot: slot.slot, publicKey: key)), slot.slot == .authentication)
        }
    }

    func testReferenceMatchingRequiresPIVNameAndSlot() throws {
        let publicKey = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        let key = try XCTUnwrap(SSHPublicKey(publicKey))
        let name = "sk-ssh-ed25519@openssh.com"
        let blob = Data([0, 0, 0, UInt8(name.utf8.count)]) + Data(name.utf8) + Data(repeating: 1, count: 36)
        let fido = try XCTUnwrap(SSHPublicKey(name + " " + blob.base64EncodedString()))
        let url = KeyIdentity.directory.appendingPathComponent("YKCS11-9c-example.pub")
        let reference = KeyIdentity(url: url, key: key)
        XCTAssertFalse(KeyIdentity(url: url, key: fido).missing(on: device))
        let unrelated = KeyIdentity.directory.appendingPathComponent("other-9c-example.pub")
        XCTAssertFalse(KeyIdentity(url: unrelated, key: key).missing(on: device))
        device.slots[0].publicKey = publicKey
        XCTAssertTrue(reference.missing(on: device))
        device.slots[1].publicKey = publicKey
        XCTAssertFalse(reference.missing(on: device))
        device.slots[1].publicKey = .ed25519(Ed25519.PublicKey(keyData: Data(repeating: 2, count: 32))!)
        XCTAssertTrue(reference.missing(on: device))
    }

    func testPresetsAndWarnings() {
        XCTAssertEqual(PIVPreset.recommended.policy, PIVPolicy(pin: .once, touch: .always))
        XCTAssertEqual(PIVPreset.convenient.policy, PIVPolicy(pin: .never, touch: .always))
        XCTAssertEqual(PIVPreset.strict.policy, PIVPolicy(pin: .always, touch: .always))
        XCTAssertNil(PIVPreset.custom.policy)
        for pin in [PIV.PinPolicy.never, .once, .always] {
            for touch in [PIV.TouchPolicy.never, .always, .cached] {
                let policy = PIVPolicy(pin: pin, touch: touch)
                XCTAssertEqual(policy.requiresConfirmation, pin == .never && touch == .never)
                XCTAssertEqual(policy.warning != nil, pin == .never || touch == .never)
            }
        }
        XCTAssertTrue(PIVPreset.convenient.policy?.warning?.contains("without a PIN") == true)
    }

    func testFirmwareGates() {
        device.managementKeyState = .protected
        for (version, cached, metadata, ed) in [("4.2.9", false, false, false), ("4.3.0", true, false, false),
                                               ("5.2.9", true, false, false), ("5.3.0", true, true, false),
                                               ("5.7.1", true, true, true), ("5.10.0", true, true, true)] {
            let device = KeyDevice(model: "test", serial: "42", firmware: version, apps: ["PIV"],
                                   pinAttemptsRemaining: 3, managementKeyState: .protected, slots: self.device.slots)
            XCTAssertEqual(device.supportsCachedTouch, cached)
            XCTAssertEqual(device.supportsMetadata, metadata)
            XCTAssertEqual(device.canGenerate(PIVRequest(), in: device.slots[0]), metadata)
            XCTAssertEqual(device.canGenerate(PIVRequest(type: .ed, provider: .yubico), in: device.slots[0]), ed)
        }
        device.pivFIPS = true
        XCTAssertFalse(device.canGenerate(PIVRequest(policy: PIVPolicy(pin: .never)), in: device.slots[0]))
    }

    func testReplacementSnapshotAndRecovery() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        device.managementKeyState = .protected
        let original = FakeCard()
        let create = PIVRequest(type: .ecc, provider: .yubico)
        try await device.provision(original.slot, request: create, card: original, pin: "fixture", defaults: defaults)
        let old = original.slot
        XCTAssertTrue(old.ownership.contains("Gastty"))
        XCTAssertFalse(old.ownership.contains("unknown date"))
        XCTAssertFalse(device.canGenerate(create, in: old))
        let card = FakeCard()
        card.slot = old
        device.slots[0] = old
        var request = PIVRequest(type: .ecc, provider: .yubico, policy: PIVPolicy(pin: .always, touch: .cached), operation: .replace)
        var changed = device
        changed.slots[0].certificate = nil
        XCTAssertFalse(changed.validSnapshot(device, for: .generate(request)))
        card.slot.certificate = nil
        do {
            try await device.provision(old, request: request, card: card, pin: "fixture", defaults: defaults)
            XCTFail()
        } catch { XCTAssertEqual(card.log, ["inspect 154"]) }
        card.slot = old
        card.log = []
        card.interrupt = true
        do {
            try await device.provision(old, request: request, card: card, pin: "fixture", defaults: defaults)
            XCTFail()
        } catch is CancellationError {}
        XCTAssertEqual(card.log, ["inspect 154", "read", "create 154 P-256", "verify fixture", "sign 154"])
        XCTAssertTrue(device.isPending(card.slot, defaults: defaults))
        XCTAssertTrue(device.canGenerate(PIVRequest(operation: .replace), in: card.slot, defaults: defaults))
        var unexpected = card.slot
        unexpected.certificate = nil
        XCTAssertFalse(device.isPending(unexpected, defaults: defaults))
        XCTAssertEqual(card.slot.policy, request.policy)
        card.interrupt = false
        card.log = []
        request.operation = .finish
        request.provider = .apple
        XCTAssertTrue(device.canGenerate(request, in: card.slot, defaults: defaults))
        try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
        XCTAssertEqual(card.log, ["inspect 154", "read", "verify fixture", "sign 154",
                                  "inspect 154", "read", "write 2 59", "read", "store 154", "inspect 154"])
        XCTAssertEqual(card.slot.certificate?.publicKey, card.slot.publicKey)
        XCTAssertNotEqual(card.slot.publicKey, old.publicKey)
        let identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-old.pub"), key: try XCTUnwrap(old.key))
        XCTAssertFalse(identity.missing(on: nil))
        XCTAssertFalse(identity.missing(on: device))
        device.slots[0] = card.slot
        XCTAssertTrue(identity.missing(on: device))
        device.slots[0] = CardSlot(slot: .authentication)
        XCTAssertTrue(identity.missing(on: device))
        device.slots[0].unknown = true
        XCTAssertFalse(identity.missing(on: device))
    }
}

extension SecurityKeyTests {
    @MainActor func testPolicyPassedToCardAndCertificateSigned() async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        device.managementKeyState = .protected
        for pin in [PIV.PinPolicy.never, .once, .always] {
            for touch in [PIV.TouchPolicy.never, .always, .cached] {
                let card = FakeCard()
                let policy = PIVPolicy(pin: pin, touch: touch)
                let request = PIVRequest(type: .ecc, provider: .yubico, policy: policy)
                let prompt = PIVTouchPrompt()
                var events = [String?]()
                prompt.onChange = { events.append($0) }
                try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults, touch: prompt)
                XCTAssertEqual(events, touch == .never ? [] : [device.model, nil])
                XCTAssertEqual(card.slot.policy, policy)
                XCTAssertEqual(card.log.contains("verify fixture"), pin == .always)
                try checkSignature(XCTUnwrap(card.slot.certificate), algorithm: .ecdsaSignatureMessageX962SHA256)
            }
        }
    }

    @MainActor func testTouchPromptDismissesOnFailureAndIgnoresLateEvents() async {
        let prompt = PIVTouchPrompt()
        var events = [String?]()
        prompt.onChange = { events.append($0) }
        do {
            _ = try await PIVPolicy().signing(on: device.model, prompt: prompt) { @Sendable in
                throw KeyFailure("Interrupted")
            }
            XCTFail()
        } catch {
            XCTAssertEqual(events, [device.model, nil])
        }
        prompt.show(device.model)
        prompt.close()
        prompt.show("Late request")
        XCTAssertEqual(events, [device.model, nil, device.model, nil])
    }

    @MainActor func testProviderTouchTraceMatchesSlotKeyAndPolicy() async throws {
        let publicKey = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        let key = try XCTUnwrap(SSHPublicKey(publicKey))
        var identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-example.pub"), key: key)
        let prompt = PIVTouchPrompt()
        var events = [String?]()
        prompt.onChange = { events.append($0) }
        device.slots[0].publicKey = publicKey
        device.slots[0].policy = PIVPolicy(touch: .never)
        XCTAssertFalse(PIVSigningTrace(cards: [device], identities: [identity]).expectsTouch)
        device.slots[0].policy = PIVPolicy(touch: .cached)
        identity.pinNever = true
        XCTAssertFalse(PIVSigningTrace(cards: [device], identities: [identity]).expectsTouch)
        identity.pinNever = false
        let wrongSlot = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9c-example.pub"), key: key)
        XCTAssertFalse(PIVSigningTrace(cards: [device], identities: [wrongSlot]).expectsTouch)
        let trace = PIVSigningTrace(cards: [device], identities: [identity])
        let start = "debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:"
        trace.consume("debug1: Authenticating to example\n" + start + "wrong\n", prompt: prompt)
        XCTAssertTrue(events.isEmpty)
        var received = ""
        let runner = KeyCommandRunner { lines in
            received += lines
            trace.consume(lines, prompt: prompt)
            prompt.beginPIN()
        }
        let script = #"printf '%s' "$1" >&2; sleep 0.02; printf '%s\r\n\377\n' "$2" >&2"#
        let result = try await runner.run("/bin/sh", ["-c", script, "fixture", start, key.fingerprint])
        XCTAssertTrue(result.error.contains(start + key.fingerprint))
        XCTAssertEqual(received, result.error)
        XCTAssertTrue(received.contains("\u{FFFD}"))
        XCTAssertTrue(events.isEmpty)
        prompt.endPIN(submitted: true)
        XCTAssertEqual(events, [device.model])
        trace.consume("debug3: send packet: type 50\n", prompt: prompt)
        XCTAssertEqual(events, [device.model, nil])
        trace.consume(start + key.fingerprint + "\n", prompt: prompt)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(events, [device.model, nil, device.model])
        trace.consume("sign_and_send_pubkey: signing failed for fixture\n", prompt: prompt)
        trace.consume("Authenticated to example\n" + start + key.fingerprint + "\n", prompt: prompt)
        XCTAssertFalse(trace.expectsTouch)
        trace.consume("debug1: Authenticating to example\n" + start + key.fingerprint + "\n", prompt: prompt)
        XCTAssertEqual(events, [device.model, nil, device.model, nil])
    }

    @MainActor func testProviderTouchWaitsForPINAndDiscardsCancelledRequests() async throws {
        let prompt = PIVTouchPrompt()
        var events = [String?]()
        prompt.onChange = { events.append($0) }
        prompt.show(device.model, waitingForPIN: true)
        prompt.beginPIN()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(events.isEmpty)
        prompt.endPIN(submitted: true)
        XCTAssertEqual(events, [device.model])
        prompt.beginPIN()
        XCTAssertEqual(events, [device.model, nil])
        prompt.show("Another device", waitingForPIN: true)
        prompt.endPIN(submitted: false)
        prompt.show("Late request")
        XCTAssertEqual(events, [device.model, nil])
    }

    @MainActor func testTraceRetiresEachProviderHopBeforeRemoteOutput() throws {
        let jumpKey = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        let hostKey = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 2, count: 32))!)
        let jump = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-hop.pub"), key: try XCTUnwrap(SSHPublicKey(jumpKey)))
        let host = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9c-host.pub"), key: try XCTUnwrap(SSHPublicKey(hostKey)))
        device.slots[0].publicKey = jumpKey
        device.slots[1].publicKey = hostKey
        device.slots[0].policy = PIVPolicy()
        device.slots[1].policy = PIVPolicy()
        let prompt = PIVTouchPrompt()
        var events = [String?]()
        prompt.onChange = { events.append($0) }
        let start = "debug1: Authenticating to example\n"
        let done = "Authenticated to example\n"
        func sign(_ identity: KeyIdentity, _ trace: PIVSigningTrace) {
            let line = "debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:" + identity.key.fingerprint
            trace.consume(line, prompt: prompt)
            prompt.beginPIN()
            prompt.endPIN(submitted: true)
        }
        let jumpOnly = PIVSigningTrace(cards: [device], identities: [jump, nil])
        jumpOnly.consume(start + done + start, prompt: prompt)
        sign(jump, jumpOnly)
        XCTAssertFalse(jumpOnly.expectsTouch)
        XCTAssertTrue(events.isEmpty)
        let both = PIVSigningTrace(cards: [device], identities: [jump, host])
        both.consume(start, prompt: prompt)
        sign(host, both)
        XCTAssertTrue(events.isEmpty)
        sign(jump, both)
        both.consume(done + start, prompt: prompt)
        sign(jump, both)
        XCTAssertEqual(events, [device.model, nil])
        sign(host, both)
        both.consume(done, prompt: prompt)
        XCTAssertFalse(both.expectsTouch)
        XCTAssertEqual(events, [device.model, nil, device.model, nil])
        events = []
        let viaJump = PIVSigningTrace(cards: [device], identities: [host], implicitJumps: 1)
        viaJump.consume(start, prompt: prompt)
        sign(host, viaJump)
        XCTAssertTrue(events.isEmpty)
        viaJump.consume(done + start, prompt: prompt)
        sign(host, viaJump)
        viaJump.consume("debug1: Sending command: true\n" + start, prompt: prompt)
        sign(host, viaJump)
        XCTAssertEqual(events, [device.model, nil])
    }

    func testAppleCannotProvisionSignatureSlot() async throws {
        device.managementKeyState = .protected
        let card = FakeCard()
        card.slot = CardSlot(slot: .signature)
        do {
            try await device.update(card, .generate(PIVRequest(slot: .signature)), "fixture", "", "")
            XCTFail()
        } catch { XCTAssertTrue(card.log.isEmpty) }
    }
}

extension SecurityKeyTests {
    func testPKCS11FailuresDoNotEchoOutput() throws {
        func failure(_ trace: String) -> KeyInstaller.PIVFailure? {
            KeyInstaller.signingFailure(trace, usesPIV: true)
        }
        let blocked = try XCTUnwrap(failure("pkcs11_login: C_Login failed: 164"))
        XCTAssertEqual(blocked, .blocked)
        XCTAssertTrue(blocked.detail.contains("PUK"))
        XCTAssertTrue(blocked.detail.contains("Don’t retry"))
        for code in [160, 162, 163] {
            let rejection = try XCTUnwrap(failure("C_Login failed: \(code)\nC_Sign failed: 6"))
            XCTAssertEqual(rejection, .rejected)
            XCTAssertTrue(rejection.detail.contains("remaining attempts"))
        }
        for code in [6, 257] {
            let hint = try XCTUnwrap(failure("debug1: example\nC_Sign failed: \(code) private-output"))
            XCTAssertEqual(hint, .signing)
            for part in ["9A", "9C", "Yubico", "Touch", "PIN"] { XCTAssertTrue(hint.detail.contains(part)) }
            XCTAssertFalse(hint.detail.contains("private-output"))
        }
        XCTAssertEqual(failure("C_Sign failed: 60"), .other)
        XCTAssertEqual(failure("C_Login failed: 1640"), .other)
        XCTAssertEqual(failure("C_Login failed: 160\nC_Login failed: 164\nC_Sign failed: 6"), .blocked)
        XCTAssertNil(failure("Permission denied (publickey)."))
        XCTAssertNil(failure("Authenticated to example using publickey."))
        for marker in ["signing failed for sk-ssh-ed25519", "signing failed for RSA: agent refused operation"] {
            XCTAssertNil(failure(marker))
            XCTAssertNil(KeyInstaller.signingFailure(marker, usesPIV: false))
        }
        XCTAssertNil(KeyInstaller.signingFailure("C_Login failed: 164", usesPIV: false))
    }

    func testPaneRequiresRecentPIVAuthenticationFailure() {
        let marker = "C_Sign failed: 6\nsign_and_send_pubkey: signing failed for RSA"
        let denied = "me@host: Permission denied (publickey)."
        XCTAssertEqual(KeyInstaller.paneFailure(marker + "\n" + denied, usesPIV: true), .signing)
        let jump = marker + "\n" + denied + "\nkex_exchange_identification: Connection closed by remote host" +
            "\nConnection closed by UNKNOWN port 65535"
        XCTAssertEqual(KeyInstaller.paneFailure(jump, usesPIV: true), .signing)
        XCTAssertNil(KeyInstaller.paneFailure(marker + "\n" + denied, usesPIV: false))
        XCTAssertNil(KeyInstaller.paneFailure(marker + "\nConnection to host closed.", usesPIV: true))
        XCTAssertNil(KeyInstaller.paneFailure(marker + "\nAuthenticated to host\n" + denied, usesPIV: true))
        XCTAssertNil(KeyInstaller.paneFailure(marker + "\nLast login: today\n" + denied, usesPIV: true))
        XCTAssertNil(KeyInstaller.paneFailure(marker + String(repeating: "\noutput", count: 8) + "\n" + denied, usesPIV: true))
        XCTAssertNil(KeyInstaller.paneFailure("sign_and_send_pubkey: signing failed for sk-ssh-ed25519", usesPIV: true))
    }

    @MainActor func testInstallerIdentifiesPIVBootstrapAndJump() throws {
        let key = try XCTUnwrap(SSHPublicKey(.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)))
        let identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-example.pub"), key: key)
        var host = SavedConnection(name: "", host: "destination", user: "me")
        var hop = SavedConnection(name: "", host: "jump", user: "me")
        host.securityKeyID = identity.id
        var target = try InstallTarget(connection: host, jump: nil, identities: [identity], account: { _ in nil })
        XCTAssertTrue(target.bootstrapUsesPIV)
        XCTAssertFalse(target.jumpUsesPIV)
        XCTAssertTrue(KeyInstaller.installationSSH(target).contains("-vvv"))
        host.securityKeyID = nil
        host.jumphostConnectionID = hop.id
        hop.securityKeyID = identity.id
        target = try InstallTarget(connection: host, jump: hop, identities: [identity], account: { _ in nil })
        XCTAssertFalse(target.bootstrapUsesPIV)
        XCTAssertFalse(KeyInstaller.installationSSH(target).contains("-vvv"))
        XCTAssertTrue(target.jumpUsesPIV)
        XCTAssertTrue(target.route.joined().contains("-vvv"))
        XCTAssertFalse(try host.jumpRoute(hop, identities: [identity]).arguments.joined().contains("-vvv"))
    }
}

extension SecurityKeyTests {
    func testCHUIDEncoding() throws {
        let guid = try XCTUnwrap(UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        let expected = "3019d4e739da739ced39ce739d836858210842108421c84210c3eb3410"
            + "000102030405060708090a0b0c0d0e0f350832303330303130313e00fe00"
        XCTAssertEqual(PIVCHUID.encode(guid: guid), KeyDevice.hex(expected, 59))
        XCTAssertNotEqual(PIVCHUID.encode()[29..<45], PIVCHUID.encode()[29..<45])
    }

    func testCHUIDReadFailureStopsBeforeGenerationAndExistingObjectIsPreserved() async throws {
        let card = FakeCard()
        device.managementKeyState = .protected
        let request = PIVRequest(type: .ecc, provider: .yubico)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        card.unreadableCHUID = true
        do {
            try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
            XCTFail()
        } catch { XCTAssertEqual(card.log, ["inspect 154", "read"]) }
        card.unreadableCHUID = false
        card.objects[PIV.ObjectId.chuid] = Data()
        try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
        XCTAssertEqual(card.objects[PIV.ObjectId.chuid], Data())
        XCTAssertFalse(card.log.contains { $0.hasPrefix("write") })
        XCTAssertNotNil(card.slot.certificate)
    }

    func testInterruptedCHUIDCanFinishWithoutReplacingKey() async throws {
        let card = FakeCard()
        device.managementKeyState = .protected
        var request = PIVRequest(type: .ecc, provider: .yubico)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        card.interruptCHUID = true
        do {
            try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
            XCTFail()
        } catch is CancellationError {}
        XCTAssertTrue(device.isPending(card.slot, defaults: defaults))
        XCTAssertNil(card.slot.certificate)
        card.interruptCHUID = false
        request.operation = .finish
        try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
        XCTAssertEqual(card.log.filter { $0.hasPrefix("create") }.count, 1)
        XCTAssertEqual(card.objects[PIV.ObjectId.chuid]?.count, 59)
        XCTAssertEqual(card.slot.certificate?.publicKey, card.slot.publicKey)
        XCTAssertNil(defaults.string(forKey: device.progressKey(card.slot)))
    }

    func testRepairRequiresMissingCHUIDAndMatchingCertificate() async throws {
        let card = FakeCard()
        device.managementKeyState = .custom(24)
        try await device.inspectCHUID(card)
        XCTAssertNil(device.repairSlot)
        let key = try await card.create(PIVRequest(type: .ecc))
        card.slot.certificate = try await Enrollment.ecc.certificate(key: key) { try card.signer.signature(for: $0).derRepresentation }
        device.slots[0] = card.slot
        try await device.inspectCHUID(card)
        let before = device
        XCTAssertTrue(device.validSnapshot(before, for: .repairCHUID))
        XCTAssertEqual(KeyPrompt(device, .repairCHUID).action, .repairCHUID)
        device.slots[0].certificate = nil
        XCTAssertFalse(device.validSnapshot(before, for: .repairCHUID))
        device = before
        card.unreadableCHUID = true
        do { try await device.inspectCHUID(card); XCTFail() } catch { XCTAssertNil(device.repairSlot) }
        card.unreadableCHUID = false
        card.log = []
        let management = String(repeating: "a1", count: 24)
        try await before.update(card, .repairCHUID, "fixture", "", management)
        XCTAssertEqual(card.log, ["auth 24", "verify fixture", "inspect 154", "read", "write 2 59", "read"])
        XCTAssertTrue(card.slot.matches(before.slots[0]))
        try await device.inspectCHUID(card)
        XCTAssertNil(device.repairSlot)
        XCTAssertFalse(device.validSnapshot(before, for: .repairCHUID))
        do { try await before.update(card, .repairCHUID, "fixture", "", management); XCTFail() }
        catch { XCTAssertEqual(card.log.filter { $0.hasPrefix("write") }.count, 1) }
    }

    func testCHUIDReadbackMustMatchBeforeCertificateWrite() async throws {
        let card = FakeCard()
        card.corruptCHUID = true
        device.managementKeyState = .protected
        let request = PIVRequest(type: .ecc, provider: .yubico)
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        do {
            try await device.provision(card.slot, request: request, card: card, pin: "fixture", defaults: defaults)
            XCTFail()
        } catch {
            XCTAssertEqual(card.log.suffix(2), ["write 2 59", "read"])
            XCTAssertTrue(device.isPending(card.slot, defaults: defaults))
            XCTAssertNil(card.slot.certificate)
        }
    }
}

extension SecurityKeyTests {
    @MainActor func testInstallerUsesOrdinaryLoginForRemovedDestinationKey() throws {
        var host = SavedConnection(name: "", host: "destination", user: "me", identityFile: "/keys/ordinary", credentialID: UUID())
        host.securityKeyID = "PIV-9c-removed.pub"
        let target = try InstallTarget(connection: host, jump: nil, identities: [], account: { _ in "me" })
        XCTAssertTrue(target.confirmationLabel.contains("normal login"))
        XCTAssertEqual(target.bootstrapSSH, "/usr/bin/ssh")
        XCTAssertTrue(target.bootstrapArgs.isEmpty)
        XCTAssertNil(target.bootstrapIdentity)
        XCTAssertFalse(target.bootstrapUsesPIV)
        XCTAssertTrue(target.accounts.isEmpty)
        let args = KeyInstaller.installationSSH(target)
        XCTAssertFalse(args.contains { $0.contains("PKCS11") })
        XCTAssertTrue(args.contains("/keys/ordinary"))
        XCTAssertEqual(host.securityKeyID, "PIV-9c-removed.pub")
    }

    @MainActor func testInstallerStopsForMissingProviderOrHandle() throws {
        let key = try XCTUnwrap(SSHPublicKey(.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)))
        let identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("YKCS11-9c-example.pub"), key: key)
        var host = SavedConnection(name: "", host: "destination", user: "me", securityKeyID: identity.id)
        XCTAssertThrowsError(try InstallTarget(connection: host, jump: nil, identities: [identity], ssh: { _ in nil })) {
            XCTAssertTrue($0.localizedDescription.contains("libykcs11"))
        }
        let type = "sk-ssh-ed25519@openssh.com"
        let blob = Data([0, 0, 0, UInt8(type.utf8.count)]) + Data(type.utf8) + Data(repeating: 1, count: 32)
        let fido = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent(UUID().uuidString + ".pub"),
                               key: try XCTUnwrap(SSHPublicKey(type + " " + blob.base64EncodedString())))
        host.securityKeyID = fido.id
        XCTAssertThrowsError(try InstallTarget(connection: host, jump: nil, identities: [fido])) {
            XCTAssertTrue($0.localizedDescription.contains("handle"))
        }
    }

    @MainActor func testInstallerStopsForRemovedJumpKey() {
        let hop = SavedConnection(name: "", host: "jump", user: "me", securityKeyID: "PIV-9c-removed.pub")
        let host = SavedConnection(name: "", host: "destination", user: "me", jumphostConnectionID: hop.id)
        XCTAssertThrowsError(try InstallTarget(connection: host, jump: hop, identities: [])) {
            XCTAssertTrue($0.localizedDescription.contains("jump host"))
            XCTAssertTrue($0.localizedDescription.contains("Use YubiKey"))
        }
    }
}

extension SecurityKeyTests {
    private func fixtureIdentity(in directory: URL, name: String = "PIV-9a-primary.pub") throws -> KeyIdentity {
        let key = try XCTUnwrap(SSHPublicKey(.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 3, count: 32))!)))
        return KeyIdentity(url: directory.appendingPathComponent(name), key: key)
    }

    func testRemovingKeyClearsAllReferencesOnlyAfterDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = UUID(), other = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace, other]) { workspace }
        let key = try fixtureIdentity(in: directory)
        let jump = SavedConnection(name: "", host: "jump", user: "me", isJumphost: true, securityKeyID: key.id)
        let host = SavedConnection(name: "", host: "host", user: "me", jumphostConnectionID: jump.id, securityKeyID: key.id)
        let keep = SavedConnection(name: "", host: "other", user: "me", securityKeyID: "PIV-9a-other.pub")
        store.add(jump, toWorkspaces: [other])
        store.add(host)
        store.add(keep)
        XCTAssertThrowsError(try key.removeReference(from: store))
        XCTAssertEqual(store.allConnections, [jump, host, keep])
        try Data(key.key.line.utf8).write(to: key.url)
        let changed = expectation(forNotification: ConnectionStore.changedNotification, object: store)
        changed.assertForOverFulfill = true
        XCTAssertTrue(try key.removeReference(from: store))
        wait(for: [changed], timeout: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: key.url.path))
        let reloaded = ConnectionStore(directory: directory, workspaceIDs: [workspace, other]) { workspace }
        XCTAssertEqual(reloaded.allConnections.map(\.securityKeyID), [nil, nil, keep.securityKeyID])
        XCTAssertEqual(reloaded.connection(id: host.id)?.jumphostConnectionID, jump.id)
        XCTAssertEqual(reloaded.connection(id: keep.id), keep)
        var updated = try XCTUnwrap(reloaded.connection(id: host.id))
        XCTAssertTrue(updated.matchesOpenTunnel(host))
        XCTAssertTrue(updated.securityKeySummary.contains("Off"))
        updated.port = 2222
        XCTAssertFalse(updated.matchesOpenTunnel(host))
    }

    func testRemovalReportsFailedConnectionSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        let key = try fixtureIdentity(in: directory)
        try Data(key.key.line.utf8).write(to: key.url)
        store.add(SavedConnection(name: "", host: "dest", user: "me", securityKeyID: key.id))
        let global = directory.appendingPathComponent("connections.json")
        try FileManager.default.removeItem(at: global)
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: false)
        XCTAssertFalse(try key.removeReference(from: store))
        XCTAssertNil(store.allConnections.first?.securityKeyID)
        try FileManager.default.removeItem(at: global)
        store.flushPending()
        let reloaded = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        XCTAssertNil(try XCTUnwrap(reloaded.allConnections.first).securityKeyID)
    }

    @MainActor func testInstallUpdatesOnlyVerifiedEligibleConnectionsAndKeepsEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        let key = try fixtureIdentity(in: directory)
        let other = try fixtureIdentity(in: directory, name: "PIV-9a-other.pub")
        let keys = [key, other]
        var hosts = ["off", "missing", "valid", "failed", "cancelled", "edited", "deleted", "switched"].map {
            SavedConnection(name: "", host: $0, user: "me")
        }
        hosts[1].securityKeyID = "PIV-9c-gone.pub"
        hosts[2].securityKeyID = other.id
        for host in hosts { store.add(host) }
        let targets = try hosts.map { try InstallTarget(connection: $0, jump: nil, identities: keys) }
        let updates = hosts.map { ConnectionKeyUpdate($0, jump: nil) }
        let model = SecurityKeysModel(provider: FakeProvider([]), availability: { _ in [] })
        model.installBatch(targets, primary: key, updates: Dictionary(uniqueKeysWithValues: updates.enumerated().map { ($0, $1) }),
                           store: store, library: { keys }) { target, progress in
            var latest = try XCTUnwrap(hosts.first { $0.host == target.host })
            switch target.host {
            case "off": latest.name = "Renamed"; store.update(latest)
            case "failed": progress("Added"); throw KeyFailure("Denied")
            case "cancelled": throw CancellationError()
            case "edited": latest.port = 2222; store.update(latest)
            case "deleted": store.removeFromAllWorkspaces(latest)
            case "switched": latest.securityKeyID = other.id; store.update(latest)
            default: break
            }
            progress("Verified")
        }
        while model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        let reloaded = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        XCTAssertEqual(reloaded.allConnections.map(\.securityKeyID), [key.id, key.id, other.id, nil, nil, nil, other.id])
        XCTAssertEqual(reloaded.connection(id: hosts[0].id)?.name, "Renamed")
        XCTAssertEqual(reloaded.connection(id: hosts[5].id)?.port, 2222)
        XCTAssertNil(reloaded.connection(id: hosts[6].id))
        XCTAssertEqual(model.results.filter { $0.contains("Connection now uses") }.count, 2)
        XCTAssertEqual(model.connections, reloaded.allConnections)
    }

    @MainActor func testInstallOptOutAndBatchCancellation() async throws {
        XCTAssertNil(ConnectionKeyUpdate.checkbox(count: 0, total: 1))
        XCTAssertEqual(ConnectionKeyUpdate.checkbox(count: 1, total: 1)?.state, .on)
        XCTAssertTrue(ConnectionKeyUpdate.checkbox(count: 2, total: 2)?.title.contains("these connections") == true)
        XCTAssertTrue(ConnectionKeyUpdate.checkbox(count: 1, total: 3)?.title.contains("1 of 3") == true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        let key = try fixtureIdentity(in: directory)
        let host = SavedConnection(name: "", host: "one", user: "me")
        store.add(host)
        let target = try InstallTarget(connection: host, jump: nil, identities: [key])
        let model = SecurityKeysModel(provider: FakeProvider([]), availability: { _ in [] })
        model.installBatch([target], primary: key, updates: [:], store: store, library: { [key] }) { _, progress in
            progress("Verified")
        }
        while model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(store.allConnections, [host])
        let second = try InstallTarget(address: "me@two")
        model.installBatch([target, second], primary: key, updates: [0: ConnectionKeyUpdate(host, jump: nil)],
                           store: store, library: { [key] }) { server, progress in
            if server.host == "two" { model.cancel() } else { progress("Verified") }
        }
        while model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(store.allConnections, [host])
    }

    @MainActor func testConnectionUpdateRejectsChangedLoginOrJump() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = UUID()
        let store = ConnectionStore(directory: directory, workspaceIDs: [workspace]) { workspace }
        var jump = SavedConnection(name: "", host: "jump", user: "me")
        let host = SavedConnection(name: "", host: "host", user: "me", jumphostConnectionID: jump.id)
        store.add(jump)
        store.add(host)
        let update = ConnectionKeyUpdate(host, jump: jump)
        XCTAssertTrue(update.matches(store, keys: []))
        let edits: [(inout SavedConnection) -> Void] = [
            { $0.host = "other" }, { $0.user = "other" }, { $0.port = 2222 }, { $0.credentialID = UUID() },
            { $0.jumphostConnectionID = nil }, { $0.jumpUser = "other" }, { $0.jumpHost = "other" }, { $0.jumpPort = 2222 }
        ]
        for edit in edits {
            var changed = host
            edit(&changed)
            store.update(changed)
            XCTAssertFalse(update.matches(store, keys: []))
        }
        store.update(host)
        jump.host = "replacement"
        store.update(jump)
        XCTAssertFalse(update.matches(store, keys: []))
    }
}
