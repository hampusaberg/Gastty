import Foundation

struct KeyToolResult {
    let status: Int32
    let output: String
}

protocol KeyCommandRunning {
    func run(_ executable: String, _ args: [String], input: String) throws -> KeyToolResult
}

struct KeyCommandRunner: KeyCommandRunning {
    // Only small, bounded inputs. Never forward output to the console or error UI.
    func run(_ executable: String, _ args: [String], input: String = "") throws -> KeyToolResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        let stdin = Pipe()
        let output = Pipe()
        task.standardInput = stdin
        task.standardOutput = output
        task.standardError = output
        try task.run()
        if !input.isEmpty { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return KeyToolResult(status: task.terminationStatus, output: String(data: data, encoding: .utf8) ?? "")
    }
}

