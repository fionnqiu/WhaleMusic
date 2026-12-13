import Foundation
import Security
import WhaleCoreBindings
import XCTest
@testable import WhaleMusic

// 所有场景只操作临时目录和注入的钥匙串，使用真实 Rust 引擎验证密文读回。
final class CredentialKeyStoreTests: XCTestCase {
    private typealias Keychain = CredentialKeyStore.Keychain
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent(".wm_keystore.hex") }
    private let key = String(repeating: "ab", count: 32)

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func readOnly(_ read: @escaping () throws -> String?) -> Keychain {
        Keychain(read: read, add: { _ in
            XCTFail("已有凭据或读取失败时禁止创建密钥")
            return errSecNotAvailable
        })
    }

    private func storeCookie(using keychain: Keychain) throws {
        let engine = try CredentialKeyStore.openEngine(in: directory, keychain: keychain)
        try engine.setPluginUserVars(pluginId: "wy", vars: ["cookie": "fixture"])
    }

    private func checkCookie(using keychain: Keychain) throws {
        let engine = try CredentialKeyStore.openEngine(in: directory, keychain: keychain)
        let plugin = try engine.listPlugins().first { $0.id == "wy" }
        XCTAssertEqual(plugin?.userVarsValues["cookie"], "fixture")
    }

    func testLockedMissingAndWrongKeyPreserveDatabaseForRetry() throws {
        try storeCookie(using: readOnly { self.key })
        let unavailable = readOnly { throw CredentialKeyStore.Failure.keyUnavailable }
        for source in [unavailable, readOnly { nil }, readOnly { String(repeating: "cd", count: 32) }] {
            XCTAssertThrowsError(try CredentialKeyStore.openEngine(in: directory, keychain: source))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        try checkCookie(using: readOnly { self.key })
    }

    func testFallbackSurvivesKeychainRecoveryAndConflict() throws {
        try storeCookie(using: .isolated)
        let original = try Data(contentsOf: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        try checkCookie(using: readOnly { nil })
        try checkCookie(using: readOnly { self.key })
        try checkCookie(using: readOnly { throw CredentialKeyStore.Failure.keyUnavailable })
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testKeychainWinsWhenStaleFileCannotDecrypt() throws {
        try storeCookie(using: readOnly { self.key })
        let stale = String(repeating: "cd", count: 32)
        try stale.write(to: file, atomically: true, encoding: .utf8)
        try checkCookie(using: readOnly { self.key })
        XCTAssertThrowsError(try CredentialKeyStore.openEngine(in: directory, keychain: .isolated))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), stale)
    }

    func testDuplicateAddRereadsWinner() throws {
        var reads = 0
        let source = Keychain(read: {
            reads += 1
            return reads == 1 ? nil : self.key
        }, add: { _ in errSecDuplicateItem })
        try storeCookie(using: source)
        XCTAssertEqual(reads, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try checkCookie(using: readOnly { self.key })
    }

    // 允许旧明文库首次创建密钥，并确认之后只需原密钥即可恢复。
    func testLegacyPlaintextUpgradePersistsOnlyOneKey() throws {
        do {
            let engine = try FfiWhaleEngine(dataDir: directory.path)
            try engine.setPluginUserVars(pluginId: "wy", vars: ["cookie": "fixture"])
        }
        var stored: String?
        let source = Keychain(read: { stored }, add: { candidate in
            XCTAssertNil(stored)
            stored = candidate
            return errSecSuccess
        })
        try checkCookie(using: source)
        XCTAssertEqual(stored?.count, 64)
        try checkCookie(using: source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testMalformedFileDoesNotTriggerCreation() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let invalid = String(repeating: "z", count: 64)
        try invalid.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CredentialKeyStore.openEngine(in: directory, keychain: readOnly { nil }))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), invalid)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("whalemusic.db").path))
    }
}
