#!/usr/bin/env bash
# Measure production Quick Connect filtering on an isolated synthetic workspace.
# Pass a revision to substitute its ConnectionStore.swift for a comparison.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
src=Sources/TerminalApp
store="$src/SavedConnections/ConnectionStore.swift"
if [[ $# -gt 0 ]]; then
  git show "$1:$store" > "$tmp/ConnectionStore.swift"
  store="$tmp/ConnectionStore.swift"
fi
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

struct Global: Encodable {
    let version = 1
    let connections: [SavedConnection]
}
struct File: Encodable {
    let version = 3
    let folders: [ConnectionFolder] = []
    let refs: [WorkspaceConnectionRef]
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let id = UUID()
let folder = directory.appendingPathComponent("workspaces").appendingPathComponent(id.uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for count in [100, 1000, 5000] {
    let records = (0..<count).map { SavedConnection(name: "Host \($0)", host: "host\($0).test", user: "alex") }
    let refs = records.reversed().map { WorkspaceConnectionRef(connectionID: $0.id) }
    try JSONEncoder().encode(Global(connections: records)).write(to: directory.appendingPathComponent("connections.json"))
    try JSONEncoder().encode(File(refs: refs)).write(to: folder.appendingPathComponent("connections.json"))
    let store = ConnectionStore(directory: directory, workspaceIDs: [id]) { id }
    let query = "host\(count - 1).test"
    precondition(store.filtered(by: query).first?.id == records.last?.id)
    let samples = (0..<21).map { _ -> Double in
        let start = DispatchTime.now()
        let hits = store.filtered(by: query)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        precondition(hits.count == 1)
        return Double(elapsed) / 1e6
    }
    print(String(format: "%d records, median %.3f ms/filter", count, samples.sorted()[10]))
}
SWIFT
swiftc -O "$tmp/main.swift" "$store" "$src"/SavedConnections/{SavedConnection,CredentialStore,AskpassSession}.swift \
  Sources/Auth/AskpassMessage.swift "$src"/SecurityKeys/{SSHKey,KeyInstaller,KeyCommandRunner}.swift \
  "$src"/Persistence/{SavedConnectionDecoding,PrivateStorage}.swift "$src"/Workspaces/{Workspace,WorkspaceStore}.swift \
  -o "$tmp/measure"
"$tmp/measure" "$tmp"
