import Foundation

func fallback(_ prompt: AskpassMessage) -> Never {
    guard !prompt.authenticated, prompt.hint != "none" else { exit(0) }
    let kind = prompt.classify(accounts: [])
    guard kind != .changedHost, kind != .pin else { exit(1) }
    let flags = RPP_REQUIRE_TTY | (kind == .confirm ? RPP_ECHO_ON : 0)
    guard let response = readResponse(prompt.text, flags: flags) else { exit(1) }
    if prompt.hint == "confirm" {
        guard response.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yes" else { exit(1) }
        print("yes")
    } else {
        print(response)
    }
    exit(0)
}

func readResponse(_ prompt: String, flags: Int32) -> String? {
    var bytes = [CChar](repeating: 0, count: 4096)
    defer {
        bytes.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { _ = memset_s(base, buffer.count, 0, buffer.count) }
        }
    }
    guard readpassphrase(prompt, &bytes, bytes.count, flags) != nil else { return nil }
    return String(cString: bytes)
}

let env = ProcessInfo.processInfo.environment
let completed = CommandLine.arguments.dropFirst().elementsEqual(["--gastty", "authenticated"])
guard completed || CommandLine.arguments.count == 2 else { exit(1) }
let request = AskpassMessage(id: UUID(), text: CommandLine.arguments[1], hint: env["SSH_ASKPASS_PROMPT"] ?? "",
                             parentPID: getppid(), authenticated: completed)
guard let path = env["GASTTY_PROMPT_PORT"] else { fallback(request) }
let timeout = env["GASTTY_PROMPT_TIMEOUT"].flatMap(TimeInterval.init) ?? 60
guard timeout > 0, timeout <= 120 else { exit(1) }
do {
    let channel = try AskpassSocket(timeout: timeout + 5)
    do {
        try channel.open(path, listening: false)
    } catch POSIXError.ENOENT {
        fallback(request)
    } catch POSIXError.ECONNREFUSED {
        fallback(request)
    }
    guard let helper = Bundle.main.executableURL else { throw POSIXError(.ENOENT) }
    let peer = try channel.peer(identifier: AskpassSigning.applicationIdentifier(containing: helper))
    guard peer.pid > 1, AskpassSocket.descends(getppid(), from: peer.pid) else { throw POSIXError(.EACCES) }
    try channel.send(request)
    let reply = try channel.receive()
    guard reply.id == request.id else { throw POSIXError(.EINVAL) }
    if reply.refused {
        fputs("Gastty refused the SSH prompt because it could not verify the requesting process.\n", stderr)
        exit(1)
    }
    guard !reply.cancelled, !reply.text.contains(where: \.isNewline),
          request.hint != "confirm" || reply.text == "yes" else { exit(1) }
    if !completed { print(reply.text) }
} catch {
    fputs("Gastty could not establish a verified SSH prompt session.\n", stderr)
    exit(1)
}
