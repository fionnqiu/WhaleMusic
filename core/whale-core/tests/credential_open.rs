use rusqlite::Connection;
use whale_core::storage::Database;

// 同库混放明文与密文，错误密钥必须在旧版明文迁移前退出。
#[test]
fn wrong_key_preserves_ciphertext_and_plaintext_until_retry() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("whalemusic.db");
    let key = "ab".repeat(32);
    drop(Database::open(&path).unwrap());
    let conn = Connection::open(&path).unwrap();
    let insert = "INSERT INTO plugins (id,name,version,code,user_vars_json,updated_at)
                  VALUES (?1,'测试','1','',?2,1)";
    let plain = r#"{"cookie":"fixture"}"#;
    conn.execute(insert, ["wy", plain]).unwrap();
    drop(Database::open_with_secret_key(&path, Some(&key)).unwrap());
    conn.execute(insert, ["tx", plain]).unwrap();
    let read = |id: &str| {
        conn.query_row(
            "SELECT user_vars_json FROM plugins WHERE id=?1",
            [id],
            |row| row.get::<_, String>(0),
        )
        .unwrap()
    };
    let encrypted = read("wy");
    assert!(encrypted.starts_with("enc:v1:"));
    assert!(Database::open_with_secret_key(&path, Some(&"cd".repeat(32))).is_err());
    assert_eq!(read("wy"), encrypted);
    assert_eq!(read("tx"), plain);
    let reopened = Database::open_with_secret_key(&path, Some(&key)).unwrap();
    for id in ["wy", "tx"] {
        let plugin = reopened.get_plugin(id).unwrap().unwrap();
        assert_eq!(plugin.user_vars["cookie"], "fixture");
    }
}

// 第二条损坏记录也要阻止启动，覆盖只验证首条和先执行建表两类回归。
#[test]
fn corrupt_credential_blocks_schema_changes() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("whalemusic.db");
    let conn = Connection::open(&path).unwrap();
    conn.execute_batch(
        "CREATE TABLE plugins (user_vars_json TEXT);
         INSERT INTO plugins VALUES ('{}'), (' enc:v1:broken ');",
    )
    .unwrap();
    let result = Database::open_with_secret_key(&path, Some(&"ef".repeat(32)));
    assert!(result.err().unwrap().to_string().ends_with("credential_decryption_failed"));
    let count: i64 = conn
        .query_row("SELECT COUNT(*) FROM sqlite_master WHERE type='table'", [], |row| row.get(0))
        .unwrap();
    assert_eq!(count, 1);
}
