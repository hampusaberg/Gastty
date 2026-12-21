import CryptoKit
import Foundation
import XCTest
import YubiKit

final class PIVAgentTests: XCTestCase {
    private let message = Data("test message".utf8)
    private let ed = Curve25519.Signing.PrivateKey()
    private var publicKey: PublicKey {
        .ed25519(Ed25519.PublicKey(keyData: ed.publicKey.rawRepresentation)!)
    }
    private var agent: PIVAgent { PIVAgent(key: SSHPublicKey(publicKey)!, slot: "9a") }

    private func request(_ key: SSHPublicKey, flags: Int = 0) -> Data {
        Data([13]) + SSHWire.field(Data(base64Encoded: key.blob)!) + SSHWire.field(message) + SSHWire.number(flags)
    }

    private func unpack(_ response: Data, algorithm: String) throws -> Data {
        var packet = response
        XCTAssertEqual(packet.popFirst(), 14)
        var body = try XCTUnwrap(SSHWire.readField(&packet))
        XCTAssertTrue(packet.isEmpty)
        XCTAssertEqual(SSHWire.readField(&body), Data(algorithm.utf8))
        let signature = try XCTUnwrap(SSHWire.readField(&body))
        XCTAssertTrue(body.isEmpty)
        return signature
    }

    func testInvalidRequestsNeverSign() async throws {
        let agent = agent
        let valid = request(agent.key)
        var wrong = valid
        wrong[20] ^= 1
        let invalid = [Data(), Data([11, 0]), Data([17]), Data([27]), Data([13, 255, 255, 255, 255]),
                       wrong, valid + Data([1]), request(agent.key, flags: 4), Data(repeating: 13, count: PIVAgent.limit + 1)]
        for packet in invalid + valid.indices.map({ Data(valid.prefix($0)) }) {
            let response = try await agent.reply(packet) { _ in XCTFail(); return Data() }
            XCTAssertEqual(response, Data([5]))
        }
    }

    func testRSAAlgorithms() async throws {
        let rsa = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let bytes = SecKeyCopyExternalRepresentation(rsa, nil)! as Data
        let key = PublicKey.rsa(RSA.PrivateKey(pkcs1: bytes)!.publicKey)
        let agent = PIVAgent(key: SSHPublicKey(key)!, slot: "9a")
        let slot = CardSlot(slot: .authentication, publicKey: key, policy: PIVPolicy(pin: .never, touch: .never))
        for flags in [0, 1, 3, 6, 8, 0xffffffff] {
            let response = try await agent.reply(request(agent.key, flags: flags)) { _ in XCTFail(); return Data() }
            XCTAssertEqual(response, Data([5]))
        }
        for flags in [2, 4] {
            let expected: SecKeyAlgorithm = flags == 2 ? .rsaSignatureMessagePKCS1v15SHA256 : .rsaSignatureMessagePKCS1v15SHA512
            let response = try await agent.reply(request(agent.key, flags: flags)) { input in
                try await input.checked(slot) { _ in
                    let algorithm: SecKeyAlgorithm = input.algorithm == .rsa256
                        ? .rsaSignatureMessagePKCS1v15SHA256 : .rsaSignatureMessagePKCS1v15SHA512
                    return SecKeyCreateSignature(rsa, algorithm, input.data as CFData, nil)! as Data
                }
            }
            let bytes = try unpack(response, algorithm: flags == 2 ? "rsa-sha2-256" : "rsa-sha2-512")
            XCTAssertTrue(SecKeyVerifySignature(SecKeyCopyPublicKey(rsa)!, expected, message as CFData, bytes as CFData, nil))
        }
    }

    func testMetadataIsCheckedOnEveryRequest() async throws {
        let agent = agent
        var slot = CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy(pin: .never, touch: .cached))
        var signatures = 0
        func sign() async throws -> Data {
            try await agent.reply(request(agent.key)) { input in
                try await input.checked(slot) { _ in
                    signatures += 1
                    return try self.ed.signature(for: input.data)
                }
            }
        }
        let response = try await sign()
        XCTAssertTrue(ed.publicKey.isValidSignature(try unpack(response, algorithm: "ssh-ed25519"), for: message))
        let other = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        for invalid in [CardSlot(slot: .authentication, publicKey: other, policy: slot.policy),
                        CardSlot(slot: .signature, publicKey: publicKey, policy: slot.policy),
                        CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy()),
                        CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy(pin: .defaultPolicy)),
                        CardSlot(slot: .authentication, publicKey: publicKey)] {
            slot = invalid
            do { _ = try await sign(); XCTFail() } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .changed) }
        }
        XCTAssertEqual(signatures, 1)
    }

    func testP256Encoding() async throws {
        let key = P256.Signing.PrivateKey()
        let agent = PIVAgent(key: SSHPublicKey(.ec(EC.PublicKey(x963: key.publicKey.x963Representation, curve: .secp256r1)!))!,
                             slot: "9a")
        let response = try await agent.reply(request(agent.key)) { try key.signature(for: $0.data).derRepresentation }
        var body = try unpack(response, algorithm: "ecdsa-sha2-nistp256")
        var raw = Data()
        for _ in 0..<2 {
            let integer = try XCTUnwrap(SSHWire.readField(&body))
            XCTAssertLessThan(integer.first!, 128)
            let magnitude = integer.drop(while: { $0 == 0 })
            raw += Data(repeating: 0, count: 32 - magnitude.count) + magnitude
        }
        XCTAssertTrue(body.isEmpty)
        XCTAssertTrue(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: raw), for: message))
    }

    private func scratch() throws -> URL {
        let directory = URL(fileURLWithPath: "/private/tmp/gastty-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testSocketAndSystemOpenSSH() async throws {
        let directory = try scratch()
        let agent = agent
        let listener = try PIVListener(agent) { [ed] input in try ed.signature(for: input.data) }
        defer { listener.stop() }
        func mode(_ path: String) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(agent.directory), 0o700)
        XCTAssertEqual(try mode(agent.path), 0o600)
        XCTAssertLessThan(agent.path.utf8.count, MemoryLayout.size(ofValue: sockaddr_un().sun_path))
        let env = ["SSH_AUTH_SOCK": agent.path, "HOME": directory.path, "SSH_ASKPASS_REQUIRE": "never"]
        let runner = KeyCommandRunner()
        let listing = try await runner.run("/usr/bin/ssh-add", ["-L"], environment: env)
        XCTAssertEqual(listing.status, 0, listing.error)
        XCTAssertEqual(listing.output.split(separator: "\n").count, 1)
        XCTAssertEqual(SSHPublicKey(listing.output), agent.key)
        let file = directory.appendingPathComponent("test.pub")
        try agent.key.line.write(to: file, atomically: true, encoding: .utf8)
        let result = try await runner.run("/usr/bin/ssh-keygen", ["-Y", "sign", "-f", file.path, "-n", "unit"],
                                          input: "test", environment: env)
        XCTAssertEqual(result.status, 0, result.error)
        let signature = directory.appendingPathComponent("sig")
        try result.output.write(to: signature, atomically: true, encoding: .utf8)
        let verify = try await runner.run("/usr/bin/ssh-keygen", ["-Y", "check-novalidate", "-n", "unit", "-s", signature.path],
                                          input: "test", environment: env)
        XCTAssertEqual(verify.status, 0, verify.error)
        listener.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: agent.directory))
    }

    func testRecordedPolicyAndMigrationPreserveReference() throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = try scratch()
        let selector = String(repeating: "AB", count: 20)
        let key = agent.key
        try KeyIdentity.remember(key, slot: "9a", selector: selector, in: directory, defaults: defaults)
        var saved = try XCTUnwrap(KeyIdentity.load(from: directory, defaults: defaults).first)
        let bytes = try Data(contentsOf: saved.url)
        XCTAssertFalse(saved.pinNever)
        saved.recordPolicy(from: [CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy())], defaults: defaults)
        XCTAssertFalse(saved.pinNever)
        saved.recordPolicy(from: [CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy(pin: .never))], defaults: defaults)
        let updated = try XCTUnwrap(KeyIdentity.load(from: directory, defaults: defaults).first)
        XCTAssertTrue(updated.pinNever)
        XCTAssertEqual(updated.selector, selector)
        XCTAssertEqual(updated.id, saved.id)
        XCTAssertEqual(try Data(contentsOf: updated.url), bytes)
        saved.recordPolicy(from: [CardSlot(slot: .authentication, unknown: true)], defaults: defaults)
        XCTAssertTrue(saved.pinNever)
        saved.recordPolicy(from: [CardSlot(slot: .authentication, publicKey: publicKey, policy: PIVPolicy())], defaults: defaults)
        XCTAssertFalse(saved.pinNever)
        XCTAssertFalse(try XCTUnwrap(KeyIdentity.load(from: directory, defaults: defaults).first).pinNever)
        for never in [true, false] {
            try KeyIdentity.remember(key, slot: "9a", selector: selector, pinNever: never, in: directory, defaults: defaults)
            XCTAssertEqual(KeyIdentity.load(from: directory, defaults: defaults).first?.pinNever, never)
        }
        try KeyIdentity.remember(key, slot: "9c", selector: nil, yubico: true, pinNever: true, in: directory, defaults: defaults)
        let yubico = try XCTUnwrap(KeyIdentity.load(from: directory, defaults: defaults).first(where: \.usesYubicoProvider))
        XCTAssertTrue(yubico.pinNever)
        XCTAssertEqual(yubico.ssh, "/usr/bin/ssh")
    }
}

extension PIVAgentTests {
    private func isolatedOptions(_ identity: KeyIdentity, _ agent: PIVAgent) -> [String] {
        ["-o", "PKCS11Provider=none", "-i", identity.file, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=" + agent.path,
         "-o", "ForwardAgent=no", "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no"]
    }

    @MainActor private func checkConfig(_ args: [String], _ agent: PIVAgent, _ config: URL) async throws {
        let options = ["-G", "-F", config.path] + args
        let result = try await KeyCommandRunner().run("/usr/bin/ssh", options)
        XCTAssertEqual(result.status, 0, result.error)
        let lines = result.output.components(separatedBy: .newlines)
        for option in ["identityagent " + agent.path, "identitiesonly yes", "forwardagent no", "controlmaster false", "controlpersist no"] {
            XCTAssertTrue(lines.contains(option), option)
        }
        XCTAssertFalse(lines.contains { $0.hasPrefix("pkcs11provider ") || $0.hasPrefix("controlpath ") })
        XCTAssertFalse(result.output.contains("unexpected"))
    }

    @MainActor func testDirectJumpUploadAndInstallArguments() async throws {
        let directory = try scratch()
        let config = directory.appendingPathComponent("config")
        try """
        Host *
          ForwardAgent yes
          IdentityAgent /tmp/unexpected
          PKCS11Provider /tmp/unexpected
          IdentitiesOnly no
          ControlMaster auto
          ControlPath /tmp/unexpected
          ControlPersist yes
        """.write(to: config, atomically: true, encoding: .utf8)
        var identity = KeyIdentity(url: directory.appendingPathComponent("PIV-9a-example.pub"), key: agent.key)
        try identity.key.line.write(to: identity.url, atomically: true, encoding: .utf8)
        let host = SavedConnection(name: "", host: "target.invalid", user: "me", securityKeyID: identity.id)
        let normal = try host.transport(jump: nil, identities: [identity])
        let keepalive = ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3"]
        let once = ["-o", "PKCS11Provider=/usr/lib/ssh-keychain.dylib", "-i", identity.file, "-o", "IdentitiesOnly=yes",
                    "-o", "IdentityAgent=none"] + KeyIdentity.unshared
        XCTAssertEqual(normal.options, once + keepalive)
        let shared = try await KeyCommandRunner().run("/usr/bin/ssh", ["-G", "-F", config.path] + normal.options + ["--", normal.destination])
        XCTAssertTrue(shared.output.contains("controlmaster false"))
        XCTAssertFalse(shared.output.contains("controlpath"))
        XCTAssertTrue(normal.agents.isEmpty)
        identity.pinNever = true
        let direct = try host.transport(jump: nil, identities: [identity])
        XCTAssertEqual(direct.binary, "/usr/bin/ssh")
        XCTAssertEqual(direct.agents.count, 1)
        XCTAssertEqual(direct.options, isolatedOptions(identity, direct.agents[0]) + keepalive)
        try await checkConfig(direct.options + ["--", direct.destination], direct.agents[0], config)

        let hopKey = KeyIdentity(url: directory.appendingPathComponent("YKCS11-9c-hop.pub"), key: identity.key, pinNever: true)
        try identity.key.line.write(to: hopKey.url, atomically: true, encoding: .utf8)
        let hop = SavedConnection(name: "", host: "gate.invalid", user: "hop", port: 2222, securityKeyID: hopKey.id)
        let identities = [identity, hopKey]
        let routed = try host.transport(jump: hop, identities: identities)
        XCTAssertEqual(routed.agents.count, 2)
        XCTAssertNotEqual(routed.agents[0].path, routed.agents[1].path)
        XCTAssertEqual(routed.agents[1].slot, "9c")
        func route(_ agent: PIVAgent) -> [String] {
            let prefix = KeyTools.command(["/usr/bin/ssh"] + isolatedOptions(hopKey, agent) + ["-p", "2222"])
            return ["-o", "ProxyCommand=" + prefix + " -W '[%h]:%p' -- 'hop@gate.invalid'"]
        }
        XCTAssertEqual(routed.route, route(routed.agents[1]))
        let jumpArgs = isolatedOptions(hopKey, routed.agents[1]) + ["-p", "2222", "-W", "[target.invalid]:22", "--", "hop@gate.invalid"]
        try await checkConfig(jumpArgs, routed.agents[1], config)
        try await checkConfig(routed.options + routed.route + ["--", routed.destination], routed.agents[0], config)
        let upload = routed.forUpload()
        XCTAssertEqual(upload.options, isolatedOptions(identity, upload.agents[0]) + keepalive)
        XCTAssertEqual(upload.route, route(upload.agents[1]))
        XCTAssertNotEqual(upload.agents, routed.agents)
        var plain = host
        plain.securityKeyID = nil
        let jumpOnly = try plain.transport(jump: hop, identities: identities)
        XCTAssertEqual(jumpOnly.options, keepalive + KeyIdentity.isolated)
        XCTAssertEqual(jumpOnly.route, route(jumpOnly.agents[0]))

        let target = try InstallTarget(connection: host, jump: hop, identities: identities, account: { _ in nil })
        let bootstrap = try XCTUnwrap(target.bootstrapAgent)
        let jump = try XCTUnwrap(target.jumpAgent)
        let common = ["-T", "-a", "-x", "-o", "ConnectTimeout=15", "-o", "ClearAllForwardings=yes",
                      "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "RemoteCommand=none",
                      "-o", "NumberOfPasswordPrompts=1"] + route(jump)
        let install = KeyInstaller.installationSSH(target)
        let prefix = ["/usr/bin/ssh", "-o", "StrictHostKeyChecking=ask"] + isolatedOptions(identity, bootstrap)
        XCTAssertEqual(install, prefix + common + ["--", "me@target.invalid"])
        try await checkConfig(Array(install.dropFirst()), bootstrap, config)
        let primary = identity.authentication
        let verification = try XCTUnwrap(primary.agent)
        let proof = KeyInstaller.verify(target, ssh: "/usr/bin/ssh", identity: primary.args)
        let verifyPrefix = ["/usr/bin/ssh", "-vvv", "-o", "FingerprintHash=sha256", "-o", "StrictHostKeyChecking=yes",
                            "-o", "PreferredAuthentications=publickey", "-o", "PasswordAuthentication=no",
                            "-o", "KbdInteractiveAuthentication=no", "-o", "BatchMode=no"]
        XCTAssertEqual(proof, verifyPrefix + common + isolatedOptions(identity, verification) + ["--", "me@target.invalid", "true"])
        try await checkConfig(Array(proof.dropFirst()), verification, config)
    }
}

extension PIVAgentTests {
    private actor Events {
        var entries = [String]()
        func add(_ value: String) { entries.append(value) }
    }

    func testContentionAndUnplugNeverRepeatSignature() async throws {
        let request = PIVSignRequest(key: agent.key, slot: .authentication, algorithm: .ed, data: message)
        let events = Events()
        var tries = 0
        do {
            _ = try await request.findCard(devices: { [1, 2] }) { card in
                await events.add("open \(card)")
                if card == 2 {
                    tries += 1
                    if tries == 1 { throw POSIXError(.EBUSY) }
                }
                let key = card == 2 ? self.publicKey : PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
                let slot = CardSlot(slot: .authentication, publicKey: key, policy: PIVPolicy(pin: .never))
                return PIVSignRequest.Card(metadata: slot, sign: { _ in
                    await events.add("sign \(card)")
                    throw POSIXError(.ENODEV)
                }, close: { await events.add("close \(card)") })
            }
            XCTFail()
        } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .touch) }
        let entries = await events.entries
        XCTAssertEqual(entries, ["open 1", "close 1", "open 2", "open 1", "close 1", "open 2", "sign 2", "close 2"])
        do {
            _ = try await request.findCard(devices: { [Int]() }) { _ in XCTFail(); throw POSIXError(.EIO) }
            XCTFail()
        } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .unavailable) }
    }

    func testBusyAndEmptyCardsReportTheRightProblem() async throws {
        let request = PIVSignRequest(key: agent.key, slot: .authentication, algorithm: .ed, data: message)
        let other = PublicKey.ed25519(Ed25519.PublicKey(keyData: Data(repeating: 1, count: 32))!)
        let mismatch = PIVSignRequest.Card(metadata: CardSlot(slot: .authentication, publicKey: other, policy: PIVPolicy(pin: .never)),
                                           sign: { _ in XCTFail(); return Data() }, close: {})
        var opened = 0
        do {
            _ = try await request.findCard(devices: { [1, 2] }) { card in
                opened += 1
                if card == 2 { throw POSIXError(.EBUSY) }
                return mismatch
            }
            XCTFail()
        } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .unavailable) }
        XCTAssertEqual(opened, 8)
        opened = 0
        var scans = 0
        do {
            _ = try await request.findCard(devices: {
                scans += 1
                return scans == 1 ? [1, 2] : []
            }, open: { card in
                if card == 2 { throw POSIXError(.EBUSY) }
                return mismatch
            })
            XCTFail()
        } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .unavailable) }
        XCTAssertEqual(scans, 2)
        do {
            _ = try await request.findCard(devices: { [1] }) { _ in
                opened += 1
                throw KeyInstaller.PIVFailure.changed
            }
            XCTFail()
        } catch { XCTAssertEqual(error as? KeyInstaller.PIVFailure, .changed) }
        XCTAssertEqual(opened, 1)
    }

    func testIntegerPadding() {
        XCTAssertEqual(SSHWire.integer(Data([0, 0, 0x80])), Data([0, 0, 0, 2, 0, 0x80]))
        XCTAssertEqual(SSHWire.integer(Data([0, 0x7f])), Data([0, 0, 0, 1, 0x7f]))
    }

    func testConcurrentSignaturesWaitForRelease() async throws {
        let events = Events()
        let queue = PIVSigningQueue()
        try await withThrowingTaskGroup(of: Data.self) { group in
            for index in 0..<2 {
                group.addTask {
                    try await queue.run {
                        await events.add("open \(index)")
                        try await Task.sleep(for: .milliseconds(20))
                        await events.add("close \(index)")
                        return Data()
                    }
                }
            }
            try await group.waitForAll()
        }
        let entries = await events.entries
        XCTAssertTrue(entries == ["open 0", "close 0", "open 1", "close 1"] ||
                      entries == ["open 1", "close 1", "open 0", "close 0"])
    }

    func testStaleCleanupSkipsRunningProcessAndLinks() throws {
        let directory = try scratch()
        let stale = directory.appendingPathComponent("gastty-piv-2147483647-" + UUID().uuidString)
        let current = directory.appendingPathComponent("gastty-piv-\(getpid())-" + UUID().uuidString)
        let link = directory.appendingPathComponent("gastty-piv-2147483647-" + UUID().uuidString)
        let manager = FileManager.default
        for path in [current, stale] {
            try manager.createDirectory(at: path, withIntermediateDirectories: false)
            try Data().write(to: path.appendingPathComponent("agent"))
        }
        try manager.createSymbolicLink(at: link, withDestinationURL: current)
        PIVListener.cleanStale(in: directory.path)
        XCTAssertFalse(manager.fileExists(atPath: stale.path))
        XCTAssertTrue(manager.fileExists(atPath: current.appendingPathComponent("agent").path))
        XCTAssertTrue(manager.fileExists(atPath: link.path))
    }
}

extension PIVAgentTests {
    private func exchange(_ data: Data, with agent: PIVAgent) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: agent.path.utf8) }
        let status = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t($0.pointee.sa_len)) }
        }
        guard status == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw POSIXError(.EIO) }
        let count = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        XCTAssertEqual(count, data.count)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var response = Data()
        while poll(&descriptor, 1, 2000) == 1 {
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = read(fd, &bytes, bytes.count)
            if count <= 0 { return response }
            response.append(contentsOf: bytes.prefix(count))
        }
        throw POSIXError(.ETIMEDOUT)
    }

    func testFrameBoundAndForwardedSessionRejection() throws {
        let agent = agent
        let listener = try PIVListener(agent) { _ in XCTFail("Forwarded sign request"); return Data() }
        defer { listener.stop() }
        let oversized = SSHWire.number(PIVAgent.limit + 1)
        XCTAssertEqual(try exchange(oversized, with: agent), Data())
        let ext = Data([27]) + SSHWire.field(Data("session-bind@openssh.com".utf8))
        let fields = SSHWire.field(Data([1])) + SSHWire.field(Data([2])) + SSHWire.field(Data([3]))
        let forwarded = SSHWire.field(ext + fields + Data([1]))
        let local = SSHWire.field(ext + fields + Data([0]))
        let attempts = local + SSHWire.field(Data([17])) + forwarded + SSHWire.field(request(agent.key))
        let failure = SSHWire.field(Data([5]))
        XCTAssertEqual(try exchange(attempts, with: agent), failure + failure + failure)
        for invalid in [ext + fields + Data([2]), ext + fields + Data([0, 0]), ext + Data([0]), ext] {
            let packets = SSHWire.field(invalid) + SSHWire.field(request(agent.key))
            XCTAssertEqual(try exchange(packets, with: agent), failure)
        }
    }

    @MainActor func testInstallerSelectsOnlyTheCurrentIdentityAndJump() async throws {
        let directory = try scratch()
        let key = agent.key
        func identity(_ slot: String) -> KeyIdentity {
            KeyIdentity(url: directory.appendingPathComponent("PIV-\(slot)-example.pub"), key: key, pinNever: true)
        }
        let start = identity("9a"), primary = identity("9d"), jump = identity("9e")
        let host = SavedConnection(name: "", host: "dest.invalid", user: "me", securityKeyID: start.id)
        let hop = SavedConnection(name: "", host: "gate.invalid", user: "jump", securityKeyID: jump.id)
        let target = try InstallTarget(connection: host, jump: hop, identities: [start, primary, jump], account: { _ in nil })
        var states = [String]()
        try await KeyInstaller.session(target: target, primary: primary, backup: nil, execute: { args, input, agents in
            XCTAssertEqual(agents.map(\.slot), [input.isEmpty ? "9d" : "9a", "9e"])
            XCTAssertTrue(args.contains("IdentityAgent=" + agents[0].path))
            XCTAssertTrue(args.contains { $0.contains("IdentityAgent=" + agents[1].path) })
            if !input.isEmpty { return KeyToolResult(status: 0, output: "gastty-added", error: "") }
            let trace = "debug3: sign_and_send_pubkey: signing using ssh-ed25519 SHA256:" + key.fingerprint
                + "\nAuthenticated to dest.invalid ([127.0.0.1]:22) using \"publickey\"."
            return KeyToolResult(status: 0, output: "", error: trace)
        }, progress: { states.append($0) })
        XCTAssertEqual(states, ["Added", "Verified"])
    }
}

extension PIVAgentTests {
    private var loginIdentity: KeyIdentity {
        KeyIdentity(url: KeyIdentity.directory.appendingPathComponent("PIV-9a-fixture.pub"), key: agent.key)
    }

    @MainActor func testFallbackArgumentsPerHopAndPromptAccounts() throws {
        let identity = loginIdentity
        let credential = SavedCredential(name: "", user: "alex", identityFile: "/keys/credential")
        let hostOptions = ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3", "-p", "2200"]
        let keyOptions = ["-o", "PKCS11Provider=/usr/lib/ssh-keychain.dylib", "-i", identity.file,
                          "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none"] + KeyIdentity.unshared
        let keyRoute = ["-o", "ProxyCommand=" + KeyTools.command(["/usr/bin/ssh"] + keyOptions + ["-p", "2222"])
                        + " -W '[%h]:%p' -- 'sam@gate.invalid'"]
        for destinationKey in [true, false] {
            for jumpKey in [true, false] {
                let hop = SavedConnection(name: "", host: "gate.invalid", user: "sam", port: 2222,
                                          securityKeyID: jumpKey ? identity.id : nil)
                let host = SavedConnection(name: "", host: "dest.invalid", user: "ignored", port: 2200,
                                           identityFile: "/keys/host", jumphostConnectionID: hop.id,
                                           credentialID: credential.id, securityKeyID: destinationKey ? identity.id : nil)
                for presence in [YubiKeyPresence.absent, .present, .unknown] {
                    var checks = 0
                    let login = try SSHLogin(host, jump: hop, credential: credential, identities: [identity]) {
                        checks += 1
                        return presence
                    }
                    let keyed = destinationKey && presence != .absent
                    let keyedHop = jumpKey && presence != .absent
                    XCTAssertEqual(checks, destinationKey || jumpKey ? 1 : 0)
                    let expected = SavedConnection.Transport(binary: keyed ? "/usr/bin/ssh" : nil,
                        options: keyed ? keyOptions + hostOptions
                            : hostOptions + ["-i", "/keys/credential"] + (keyedHop ? KeyIdentity.unshared : []),
                        route: keyedHop ? keyRoute : ["-J", "sam@gate.invalid:2222"], destination: "alex@dest.invalid")
                    XCTAssertEqual(login.transport, expected)
                    XCTAssertEqual(login.transport.forUpload(), expected)
                    XCTAssertEqual(login.notice != nil, checks == 1 && presence == .absent)
                    let prompts = CredentialStore.promptRoute(for: login.connection, jump: login.jump, account: { _ in "alex" })
                    XCTAssertEqual(prompts.hopCount, 2)
                    XCTAssertEqual(prompts.accounts, keyed || keyedHop ? [:] : ["alex@dest.invalid": credential.id])
                }
            }
        }
    }

    @MainActor func testFallbackCommandRunsSSHAfterNotice() async throws {
        let launcher = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/gastty-ssh").path
        let directory = try scratch()
        let ssh = directory.appendingPathComponent("ssh")
        try "#!/bin/bash\nprintf 'ran notice=%s args=%s\\n' \"${GASTTY_SSH_NOTICE-}\" \"$*\"\nexit 7\n"
            .write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let identity = loginIdentity
        let host = SavedConnection(name: "", host: "dest.invalid", user: "alex", securityKeyID: identity.id)
        for manual in [false, true] {
            let login = try SSHLogin(host, jump: nil, credential: nil, identities: [identity], withoutYubiKey: manual) { .absent }
            let status = directory.appendingPathComponent("status")
            try Data().write(to: status)
            let command = "PATH=" + KeyTools.quote(directory.path) + ":$PATH; exec -l " + (try login.command(statusFile: status.path, launcher: launcher))
            let result = try await KeyCommandRunner().run("/bin/bash", ["--noprofile", "--norc", "-c", command])
            XCTAssertEqual(result.status, 7)
            XCTAssertTrue(result.output.contains("ran notice= args="), result.output)
            XCTAssertTrue(result.output.contains("alex@dest.invalid"))
            XCTAssertEqual(result.error.trimmingCharacters(in: .newlines), login.notice)
        }
    }

    func testMissingUSBVendorIsAbsent() {
        XCTAssertEqual(YubiKeyPresence.check(vendor: 0xfffe), .absent)
    }

    @MainActor func testLocalLoginLineDoesNotHideKeyFailure() throws {
        let key = loginIdentity
        let host = SavedConnection(name: "", host: "dest.invalid", user: "alex", securityKeyID: key.id)
        let login = try SSHLogin(host, jump: nil, credential: nil, identities: [key]) { .unknown }
        let refused = "Touch your YubiKey when it blinks.\nsign_and_send_pubkey: signing failed for RSA \"/keys/PIV.pub\" "
            + "from agent: agent refused operation\nalex@dest.invalid: Permission denied (publickey).\n"
        let rejected = "C_Login failed: 160\nalex@dest.invalid: Permission denied (publickey).\n"
        for origin in ["Fri Jan  2 10:19:25 on ttys005", "Fri Dec 18 08:00:01 on console", "Fri Dec 18 08:00:01 from 192.0.2.7"] {
            let local = "Last login: " + origin + "   \n"
            XCTAssertEqual(login.failure(.unavailable, output: local + refused), .unavailable, origin)
            XCTAssertEqual(login.failure(nil, output: local + rejected), .rejected, origin)
            XCTAssertTrue(login.offersNormalLogin(status: 255, hint: nil, output: local + refused), origin)
            for banner in ["", local] {
                for server in ["from 192.0.2.1", "on tty1"] {
                    let remote = banner + "Last login: Fri Jan  2 09:00:00 2026 " + server + "\n" + refused
                    XCTAssertNil(login.failure(.unavailable, output: remote), server)
                    XCTAssertFalse(login.offersNormalLogin(status: 255, hint: nil, output: remote), server)
                }
            }
        }
    }

    @MainActor func testOnlyUnsharedKeyLoginsRequestPrivateSetupConnection() throws {
        var identity = loginIdentity
        var host = SavedConnection(name: "", host: "dest.invalid", user: "alex", identityFile: "/keys/ControlPath=none",
                                   securityKeyID: identity.id)
        func requested(_ presence: YubiKeyPresence = .present) throws -> Bool {
            try SSHLogin(host, jump: nil, credential: nil, identities: [identity]) { presence }
                .command(statusFile: "test", launcher: "/gastty-ssh").contains("GASTTY_SSH_PRIVATE")
        }
        XCTAssertTrue(try requested())
        XCTAssertFalse(try requested(.absent))
        host.forwards = [PortForward(kind: .local, port: 8080, host: "localhost", destinationPort: 80)]
        XCTAssertFalse(try requested())
        host.forwards = []
        identity.pinNever = true
        XCTAssertFalse(try requested())
        XCTAssertFalse(KeyInstaller.endedAfterLogin("See Last login: on our portal\nPermission denied (publickey)."))
    }

    @MainActor func testIndependentOptOutAndOneTimeOverride() throws {
        let identity = loginIdentity
        let keepalive = ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3"]
        for destinationOptOut in [true, false] {
            var hop = SavedConnection(name: "", host: "gate.invalid", user: "sam", identityFile: "/keys/jump", securityKeyID: identity.id)
            var host = SavedConnection(name: "", host: "dest.invalid", user: "alex", jumphostConnectionID: hop.id, securityKeyID: identity.id)
            host.allowYubiKeyFallback = !destinationOptOut
            hop.allowYubiKeyFallback = destinationOptOut
            let login = try SSHLogin(host, jump: hop, credential: nil, identities: [identity]) { .absent }
            XCTAssertEqual(login.connection.securityKeyID != nil, destinationOptOut)
            XCTAssertEqual(login.jump?.securityKeyID != nil, !destinationOptOut)
            XCTAssertTrue(login.notice?.contains(destinationOptOut ? "jump host" : "destination") == true)
            XCTAssertTrue(login.offersNormalLogin(status: 255, hint: nil, output: "Permission denied (publickey)."))
            let manual = try SSHLogin(host, jump: hop, credential: nil, identities: [identity], withoutYubiKey: true) {
                XCTFail()
                return .present
            }
            let route = "ProxyCommand='/usr/bin/ssh' '-o' 'IdentitiesOnly=yes' '-i' '/keys/jump' -W '[%h]:%p' -- 'sam@gate.invalid'"
            XCTAssertEqual(manual.transport, .init(binary: nil, options: keepalive, route: ["-o", route], destination: "alex@dest.invalid"))
            XCTAssertFalse(manual.offersNormalLogin(status: 255, hint: nil, output: "Permission denied (publickey)."))
            XCTAssertEqual(try SSHLogin(host, jump: hop, credential: nil, identities: [identity]) { .present }.connection, host)
        }
    }

    @MainActor func testFallbackThenReconnectAndOptOutForBothProviders() throws {
        for name in ["PIV-9a-test.pub", "YKCS11-9c-test.pub"] {
            var identity = KeyIdentity(url: KeyIdentity.directory.appendingPathComponent(name), key: agent.key)
            var host = SavedConnection(name: "", host: "dest.invalid", user: "alex", identityFile: "/keys/normal", securityKeyID: identity.id)
            let normal = SavedConnection.Transport(binary: nil, options: ["-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3",
                                                                         "-i", "/keys/normal"], route: [], destination: "alex@dest.invalid")
            for never in [false, true] {
                identity.pinNever = never
                let absent = try SSHLogin(host, jump: nil, credential: nil, identities: [identity]) { .absent }
                XCTAssertEqual(absent.transport, normal)
                XCTAssertTrue(try absent.command(statusFile: "test", launcher: "/gastty-ssh")
                    .hasPrefix("env GASTTY_SSH_NOTICE='YubiKey not plugged in. Using your normal SSH login.' /bin/bash "))
                XCTAssertFalse(absent.offersNormalLogin(status: 255, hint: nil, output: "Permission denied (publickey)."))
            }
            for never in [false, true] where never || !identity.usesYubicoProvider {
              identity.pinNever = never
              for presence in [YubiKeyPresence.present, .unknown, .absent] {
                host.allowYubiKeyFallback = presence != .absent
                let retry = try SSHLogin(host, jump: nil, credential: nil, identities: [identity]) {
                    XCTAssertTrue(host.allowYubiKeyFallback)
                    return presence
                }
                XCTAssertNil(retry.notice)
                XCTAssertEqual(retry.transport.agents.count, never ? 1 : 0)
                let options = retry.transport.agents.first.map { isolatedOptions(identity, $0) } ?? identity.authentication.args
                XCTAssertEqual(retry.transport.options, options + Array(normal.options.prefix(4)))
                XCTAssertTrue(retry.transport.options.contains("ControlPath=none"))
                XCTAssertEqual(host.securityKeyID, identity.id)
                XCTAssertTrue(retry.offersNormalLogin(status: 255, hint: .changed, output: ""))
              }
            }
        }
    }

    @MainActor func testAuthenticationFailureButtonAndJumpOnly() throws {
        let key = loginIdentity
        let hop = SavedConnection(name: "", host: "gate.invalid", user: "sam", securityKeyID: key.id)
        let host = SavedConnection(name: "", host: "dest.invalid", user: "alex", jumphostConnectionID: hop.id)
        let login = try SSHLogin(host, jump: hop, credential: nil, identities: [key]) { .present }
        let denied = "sam@gate.invalid: Permission denied (publickey)."
        let jump = denied + "\nkex_exchange_identification: Connection closed by remote host\nConnection closed by UNKNOWN port 65535"
        for text in [denied, jump, "C_Login failed: 164", "C_Login failed: 160", "sign_and_send_pubkey: signing failed for RSA",
                     "Received disconnect from 192.0.2.1 port 22:2: Too many authentication failures\nDisconnected from 192.0.2.1 port 22",
                     "Authentication failed.", denied + "\nbanner exchange: Connection to UNKNOWN port 65535: Broken pipe"] {
            XCTAssertTrue(login.offersNormalLogin(status: 255, hint: nil, output: text + String(repeating: "\n     ", count: 1000)))
            XCTAssertFalse(login.offersNormalLogin(status: 1, hint: nil, output: text))
        }
        for tail in ["Connection to dest.invalid closed.", "Broken pipe", "Host key verification failed.", "Connection refused"] {
            XCTAssertFalse(login.offersNormalLogin(status: 255, hint: nil, output: denied + "\n" + tail))
        }
        for hint in [KeyInstaller.PIVFailure.blocked, .rejected, .touch, .changed, .unavailable] {
            XCTAssertTrue(login.offersNormalLogin(status: 255, hint: hint, output: ""))
            XCTAssertEqual(login.failure(hint, output: denied), hint)
            for ended in ["Last login: today\n$ git push\n" + denied, "client_loop: send disconnect: Broken pipe",
                          "Connection to dest.invalid closed by remote host.", "Timeout, server dest.invalid not responding."] {
                XCTAssertNil(login.failure(hint, output: ended))
                XCTAssertFalse(login.offersNormalLogin(status: 255, hint: login.failure(hint, output: ended), output: ended))
            }
        }
    }

    @MainActor func testFailedVerificationDoesNotTryNormalLogin() async throws {
        var key = loginIdentity
        key.pinNever = true
        let host = SavedConnection(name: "", host: "dest.invalid", user: "alex", identityFile: "/keys/normal", securityKeyID: key.id)
        let login = try SSHLogin(host, jump: nil, credential: nil, identities: [key]) { .absent }
        XCTAssertFalse(login.usesSecurityKey)
        let target = try InstallTarget(connection: host, jump: nil, identities: [key], account: { _ in nil })
        var calls = 0
        do {
            try await KeyInstaller.session(target: target, primary: key, backup: nil, execute: { args, input, agents in
                calls += 1
                XCTAssertFalse(args.contains("/keys/normal"))
                let agent = try XCTUnwrap(agents.first)
                XCTAssertEqual(agent.key, key.key)
                XCTAssertTrue(args.contains("IdentityAgent=" + agent.path))
                if !input.isEmpty { return KeyToolResult(status: 0, output: "gastty-added", error: "") }
                XCTAssertTrue(args.contains("PreferredAuthentications=publickey"))
                XCTAssertTrue(args.contains("PasswordAuthentication=no"))
                return KeyToolResult(status: 255, output: "", error: "Permission denied (publickey).")
            }, progress: { XCTAssertEqual($0, "Added") })
            XCTFail()
        } catch { XCTAssertTrue(error.localizedDescription.contains("Keep your existing login.")) }
        XCTAssertEqual(calls, 2)
    }

    @MainActor func testFIDOHandleDoesNotAssumeYubicoHardware() throws {
        let type = "sk-ssh-ed25519@openssh.com"
        let blob = SSHWire.field(Data(type.utf8)) + Data(repeating: 1, count: 36)
        let key = try XCTUnwrap(SSHPublicKey(type + " " + blob.base64EncodedString()))
        let identity = KeyIdentity(url: try scratch().appendingPathComponent("id_ed25519_sk.pub"), key: key)
        let host = SavedConnection(name: "", host: "dest.invalid", user: "alex", securityKeyID: identity.id)
        XCTAssertThrowsError(try SSHLogin(host, jump: nil, credential: nil, identities: [identity]) {
            XCTFail()
            return .absent
        })
        let manual = try SSHLogin(host, jump: nil, credential: nil, identities: [identity], withoutYubiKey: true) {
            XCTFail()
            return .present
        }
        XCTAssertFalse(manual.usesSecurityKey)
        try Data().write(to: URL(fileURLWithPath: identity.file))
        guard identity.ssh != nil else { return }
        let keyed = try SSHLogin(host, jump: nil, credential: nil, identities: [identity]) { .absent }
        XCTAssertTrue(keyed.usesSecurityKey)
        XCTAssertTrue(keyed.transport.options.contains("ControlPath=none"))
        XCTAssertTrue(keyed.offersNormalLogin(status: 255, hint: nil, output: "Permission denied (publickey)."))
    }

    func testLegacyAndExplicitFallbackPreference() throws {
        let legacy = #"{"id":"00000000-0000-0000-0000-000000000001","host":"gate","name":"","user":"sam","port":22,"securityKeyID":"key"}"#
        var host = try JSONDecoder().decode(SavedConnection.self, from: Data(legacy.utf8))
        XCTAssertTrue(host.allowYubiKeyFallback)
        let running = host
        for enabled in [false, true] {
            host.allowYubiKeyFallback = enabled
            let data = try JSONEncoder().encode(host)
            XCTAssertEqual(try JSONDecoder().decode(SavedConnection.self, from: data), host)
            XCTAssertTrue(host.matchesOpenTunnel(running))
        }
    }
}
