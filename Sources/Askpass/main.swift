import CryptoKit
import Foundation

func fallback(_ prompt: AskpassMessage) -> Never {
    // Only fall back before a request is delivered. Never repeat a cancelled PIN.
    guard !prompt.authenticated, prompt.hint != "none" else { exit(0) }
    let kind = prompt.classify(accounts: [])
    guard kind != .changedHost, kind != .pin else { exit(1) }
    var bytes = [CChar](repeating: 0, count: 4096)
    let flags = RPP_REQUIRE_TTY | (kind == .confirm ? RPP_ECHO_ON : 0)
    guard readpassphrase(prompt.text, &bytes, bytes.count, flags) != nil else { exit(1) }
    let response = String(cString: bytes)
    if prompt.hint == "confirm" {
        guard response.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "yes" else { exit(1) }
        print("yes")
    } else {
        print(response)
    }
    exit(0)
}

let env = ProcessInfo.processInfo.environment
// OpenSSH supplies a single prompt. The two-argument completion signal
// cannot be triggered by prompt text from a server.
let completed = CommandLine.arguments.dropFirst().elementsEqual(["--gastty", "authenticated"])
guard completed || CommandLine.arguments.count == 2 else { exit(1) }
let request = AskpassMessage(id: UUID(), text: CommandLine.arguments[1], hint: env["SSH_ASKPASS_PROMPT"] ?? "",
                             parentPID: getppid(), authenticated: completed)
guard let name = env["GASTTY_PROMPT_PORT"], let secret = env["GASTTY_PROMPT_KEY"],
      let data = Data(base64Encoded: secret), data.count == 32,
      let port = CFMessagePortCreateRemote(nil, name as CFString) else { fallback(request) }
let key = SymmetricKey(data: data)
guard let payload = try? request.encode(with: key) else { exit(1) }
var answer: Unmanaged<CFData>?
let timeout = env["GASTTY_PROMPT_TIMEOUT"].flatMap(TimeInterval.init) ?? 60
guard timeout > 0, timeout <= 120 else { exit(1) }
let status = CFMessagePortSendRequest(port, 1, payload as CFData, 3, timeout + 5, CFRunLoopMode.defaultMode.rawValue, &answer)
guard status == kCFMessagePortSuccess, let bytes = answer?.takeRetainedValue(),
      let reply = try? AskpassMessage.decode(bytes as Data, with: key, reply: true),
      reply.id == request.id, !reply.cancelled, !reply.text.contains(where: \.isNewline) else { exit(1) }
if request.hint == "confirm" && reply.text != "yes" { exit(1) }
if !completed { print(reply.text) }
