import Foundation
import Security
import SQLite3
import WhaleCoreBindings

/// 通过登录钥匙串或已有私有文件恢复平台凭据密钥，由内核验证后再打开原曲库。
enum CredentialKeyStore {
    private static let service = "com.whalemusic.macos.credentials"
    private static let account = "user_vars_aes256_v1"

    enum Failure: Error {
        case keyUnavailable, databaseUnavailable
    }

    // 测试目录只使用自己的私有文件，避免访问登录钥匙串或跨目录复用进程缓存。
    struct Keychain {
        let read: () throws -> String?
        let add: (String) -> OSStatus

        static let system = Keychain(read: readKeychainKey, add: addKeychainKey)
        static let isolated = Keychain(read: { nil }, add: { _ in errSecNotAvailable })
    }

    static func openEngine(
        in directory: URL,
        keychain: Keychain = .system,
        willOpenDatabase: () -> Void = {}
    ) throws -> FfiWhaleEngine {
        func openDatabase(_ key: String) throws -> FfiWhaleEngine {
            // 到这里钥匙串交互才结束，界面只需知道加载阶段，不接触密钥。
            willOpenDatabase()
            return try FfiWhaleEngine.newWithSecretKey(dataDir: directory.path, secretKeyHex: key)
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // 串行处理同目录的首次启动，防止两个进程分别生成钥匙串密钥和文件密钥。
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.databaseUnavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.databaseUnavailable }

        let file = directory.appendingPathComponent(".wm_keystore.hex")
        let fallback = Result { try readFileKey(file) }
        let stored: String?
        do {
            stored = try keychain.read().map(validatedKey)
        } catch {
            // 锁定、拒绝访问或内容异常时只允许尝试已经存在的文件密钥。
            guard let existing = try fallback.get() else { throw Failure.keyUnavailable }
            return try openDatabase(existing)
        }
        if let stored {
            do {
                return try openDatabase(stored)
            } catch FfiWhaleError.StorageError(let detail) where detail.hasSuffix("credential_decryption_failed") {
                // 旧版可能把新密钥写进钥匙串；仅认证失败时尝试原文件，保留两份候选。
                guard let existing = try fallback.get(), existing != stored else { throw Failure.keyUnavailable }
                return try openDatabase(existing)
            }
        }
        if let existing = try fallback.get() {
            return try openDatabase(existing)
        }

        // 两处均明确缺失后，再确认原库没有依赖遗失密钥的凭据。
        try checkBeforeCreation(in: directory)
        let generated = generateRandomKeyHex()
        switch keychain.add(generated) {
        case errSecSuccess:
            return try openDatabase(generated)
        case errSecDuplicateItem:
            // 并发创建时只信任已落盘的获胜者，禁止覆盖或另写回退文件。
            guard let winner = try keychain.read() else { throw Failure.keyUnavailable }
            return try openDatabase(validatedKey(winner))
        default:
            try persistFileKey(generated, at: file)
            return try openDatabase(generated)
        }
    }

    private static func validatedKey(_ raw: String) throws -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.utf8.count == 64, key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw Failure.keyUnavailable
        }
        return key.lowercased()
    }

    private static func readFileKey(_ file: URL) throws -> String? {
        do {
            return try validatedKey(String(contentsOf: file, encoding: .utf8))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private static func persistFileKey(_ key: String, at file: URL) throws {
        // 先在同目录以 0600 写完并同步，再用硬链接原子发布，目标已存在时绝不覆盖。
        var template = Array((file.path + ".XXXXXX").utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw Failure.keyUnavailable }
        defer { unlink(template) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: Data(key.utf8))
        try handle.synchronize()
        try handle.close()
        guard link(template, file.path) == 0 else { throw Failure.keyUnavailable }
    }

    private static func checkBeforeCreation(in directory: URL) throws {
        let path = directory.appendingPathComponent("whalemusic.db").path
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw Failure.databaseUnavailable }
            return
        }
        // 只读查询包含 WAL 中的已提交记录。旧版明文库仍可走内核的正常加密迁移。
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw Failure.databaseUnavailable
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT user_vars_json FROM plugins"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.databaseUnavailable
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                return
            case SQLITE_ROW:
                guard let text = sqlite3_column_text(statement, 0) else { throw Failure.databaseUnavailable }
                let raw = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.hasPrefix("enc:v1:") { throw Failure.keyUnavailable }
            default:
                throw Failure.databaseUnavailable
            }
        }
    }

    private static func generateRandomKeyHex() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // `SecRandomCopyBytes` only fails on a broken CSPRNG; `SystemRandomNumberGenerator`
            // is still cryptographically secure on Apple platforms, so it is a safe substitute.
            var generator = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: UInt8.min...UInt8.max, using: &generator)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func readKeychainKey() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { throw Failure.keyUnavailable }
        return value
    }

    private static func addKeychainKey(_ hex: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(hex.utf8),
            // Cookies must stay readable while the app plays music in the background after a reboot.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        return SecItemAdd(query as CFDictionary, nil)
    }
}
