import CryptoKit
import Foundation
import XCTest

extension PersistenceSafetyTests {
    private var archive: URL { settings.appendingPathExtension("recovery.plist") }

    private func preserve(_ bytes: Data) throws {
        try StorageLock.withLock(in: directory) {
            _ = try RecoveryCopies(source: settings).preserve(bytes, suffix: "corrupt", lockedIn: directory)
        }
        RecoveryCopies.compactionQueue.sync {}
    }

    private func archivedBytes() throws -> [Data] {
        let data = try Data(contentsOf: archive)
        XCTAssertLessThanOrEqual(data.count, RecoveryCopies.byteLimit)
        let saved = try PropertyListDecoder().decode([String: Data].self, from: data)
        XCTAssertLessThanOrEqual(saved.count, RecoveryCopies.entryLimit)
        return saved.keys.sorted().compactMap { saved[$0] }
    }

    private func looseBytes() throws -> Set<Data> {
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let loose = files.filter { $0.pathExtension == "corrupt" && !$0.lastPathComponent.contains("recovery.plist") }
        XCTAssertEqual(loose.count, 5)
        return try Set(loose.map { try Data(contentsOf: $0) })
    }

    func testRecoveryKeepsNewestDistinctEntriesAcrossCompactions() throws {
        let inputs = (0..<(RecoveryCopies.entryLimit + 9)).map { Data("broken-\($0)".utf8) }
        for bytes in inputs { try preserve(bytes) }
        XCTAssertEqual(try looseBytes(), Set(inputs.suffix(5)))
        XCTAssertEqual(try archivedBytes(), Array(inputs.dropLast(5).suffix(RecoveryCopies.entryLimit).reversed()))
        let recurring = inputs[5]
        try preserve(recurring)
        XCTAssertTrue(try looseBytes().contains(recurring))
        XCTAssertFalse(try archivedBytes().contains(recurring))
    }

    func testMatchingLooseCopyDoesNotScheduleArchiveWork() throws {
        let bytes = Data("same".utf8)
        try preserve(bytes)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: archive)
        try preserve(bytes)
        XCTAssertEqual(try Data(contentsOf: archive), damaged)
        XCTAssertFalse(fm.fileExists(atPath: archive.appendingPathExtension("corrupt").path))
    }

    func testNewAndReusedCopiesSurviveCompactionWithFutureTimestamps() throws {
        let future = Date().addingTimeInterval(86_400)
        for i in 0..<6 {
            let url = settings.appendingPathExtension("2026-01-01T00-00-00Z-\(UUID().uuidString).corrupt")
            try Data("old-\(i)".utf8).write(to: url)
            try fm.setAttributes([.modificationDate: future.addingTimeInterval(Double(i))], ofItemAtPath: url.path)
        }
        let copies = RecoveryCopies(source: settings)
        let new = Data("new".utf8)
        let reused = Data("old-0".utf8)
        let urls = try StorageLock.withLock(in: directory) {
            try [new, reused].map { try copies.preserve($0, suffix: "corrupt", lockedIn: directory) }
        }
        RecoveryCopies.compactionQueue.sync {}
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, [new, reused])
        XCTAssertEqual(try looseBytes().count, 5)
    }

    func testRecoveryBoundsEncodedArchiveBytes() throws {
        let inputs = (1...8).map { Data(repeating: UInt8($0), count: RecoveryCopies.byteLimit / 2) }
        for bytes in inputs { try preserve(bytes) }
        XCTAssertEqual(try looseBytes(), Set(inputs.suffix(5)))
        XCTAssertEqual(try archivedBytes(), [inputs[2]])
    }

    func testDamagedArchiveIsMovedAsideOnceAndCompactionContinues() throws {
        let inputs = (1...10).map { Data("failed-\($0)".utf8) }
        for bytes in inputs.prefix(6) { try preserve(bytes) }
        let corrupt = archive.appendingPathExtension("corrupt")
        for (index, invalid) in [Data("invalid".utf8), try PropertyListEncoder().encode(["bad": Data()])].enumerated() {
            try invalid.write(to: archive)
            try preserve(inputs[6 + index])
            XCTAssertEqual(try Data(contentsOf: corrupt), invalid)
            XCTAssertEqual(try archivedBytes(), [inputs[1 + index]])
        }
        for bytes in inputs.suffix(2) { try preserve(bytes) }
        XCTAssertEqual(try looseBytes(), Set(inputs.suffix(5)))
        XCTAssertEqual(try archivedBytes(), Array(inputs[2...4].reversed()))
        let names = try fm.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.filter { $0.contains("recovery.plist.corrupt") }, [corrupt.lastPathComponent])
    }

    func testLegacyRecoveryDictionaryRetainsDistinctCopies() throws {
        let bytes = Data("legacy".utf8)
        let key = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try PropertyListEncoder().encode([key: bytes]).write(to: archive)
        try preserve(Data("new".utf8))
        XCTAssertEqual(try archivedBytes(), [bytes])
    }
}
