//! The production API can't be misused (PR #140 review): without the `test-vectors` feature a
//! caller can't fix a nonce, salt or key, pick a non-active kid, forge a re-key completion report,
//! skip the §5.8 progress argument, or reuse a finished blob encryptor. Each case is a tiny crate
//! that depends on raven-crypto WITHOUT the feature and must fail to compile with the named error.
use std::path::PathBuf;
use std::process::Command;

/// (name, body, the rustc error code it must fail with, a word the diagnostic must mention)
const CASES: &[(&str, &str, &str, &str)] = &[
    ("fixed_nonce_seal", "use raven_crypto::test_vectors::seal_field_with;", "E0432", "test_vectors"),
    (
        "seal_options_arg",
        "fn f(v: &Vault, ik: &ItemKey) { let _ = seal_field(v, ItemType::Note, \"x\", Field::Title, \"t\", &ik[..], 2); }",
        "E0061",
        "seal_field",
    ),
    (
        "salted_blob_encryptor",
        "fn f(v: &Vault, ik: &ItemKey, r: &BlobRef) { let _ = BlobEncryptor::with_salt(v, &ik[..], r, [0u8; 32]); }",
        "E0599",
        "with_salt",
    ),
    (
        "fixed_salt_blob",
        "fn f(v: &Vault, ik: &ItemKey, r: &BlobRef) { let _ = encrypt_blob(v, &ik[..], r, b\"x\", Some([0u8; 32])); }",
        "E0061",
        "encrypt_blob",
    ),
    (
        "forged_completion_literal",
        "fn f() -> RekeyCompletion { RekeyCompletion { rekey_kid: 2, complete: true, problems: vec![] } }",
        "E0451",
        "private",
    ),
    (
        "forged_completion_ctor",
        "fn f() -> RekeyCompletion { RekeyCompletion::forged_for_vectors(2, true, vec![]) }",
        "E0599",
        "forged_for_vectors",
    ),
    (
        "forged_ledger_literal",
        "fn f() -> RekeyLedger { RekeyLedger { rekey_kid: 2, retired_kids: vec![1], declared_empty: true, items: Default::default() } }",
        "E0451",
        "private",
    ),
    (
        "begin_without_local_state",
        "fn f(k: &Keyset) { let _ = begin_rekey(k, &[]); }",
        "E0061",
        "begin_rekey",
    ),
    (
        "ledger_from_value",
        "fn f(v: &serde_json::Value) { let _ = RekeyLedger::from_json(v); }",
        "E0624",
        "from_json",
    ),
    (
        "keyset_from_value",
        "fn f(v: &serde_json::Value) { let _ = parse_keyset(v); }",
        "E0277",
        "KeysetJson",
    ),
    (
        "unlock_without_progress",
        "fn f(j: &str, sk: &SecretKey) { let _ = unlock_keyset(j, \"pw\", sk); }",
        "E0061",
        "unlock_keyset",
    ),
    (
        "rotate_without_progress",
        "fn f(j: &str, sk: &SecretKey) { let _ = rotate_vault_key(j, \"pw\", sk); }",
        "E0061",
        "rotate_vault_key",
    ),
    (
        "drop_without_progress",
        "fn f(j: &str, c: &RekeyCompletion) { let _ = drop_retired_keys(j, c); }",
        "E0061",
        "drop_retired_keys",
    ),
    (
        "advance_without_keychain_kids",
        "fn f(p: &KeysetProgress, k: &Keyset, v: &Vault) { let _ = advance_progress(p, k, v); }",
        "E0061",
        "advance_progress",
    ),
    (
        "encryptor_after_finish",
        "fn f(v: &Vault, ik: &ItemKey, r: &BlobRef) { let mut e = BlobEncryptor::new(v, &ik[..], r).unwrap(); let _ = e.finish(); let _ = e.update(b\"x\"); }",
        "E0382",
        "moved",
    ),
];

#[test]
fn misuse_does_not_compile_without_the_test_vectors_feature() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let work = root.join("target/api-misuse");
    let mut failures = vec![];
    // a control case that must compile, so a broken fixture can't pass as "refused"
    let control = "fn f(v: &Vault, ik: &ItemKey, j: &str, sk: &SecretKey, k: &Keyset, l: &str) { \
        let _ = seal_field(v, ItemType::Note, \"x\", Field::Title, \"t\", &ik[..]); \
        let _ = unlock_keyset(j, \"pw\", sk, &NO_PROGRESS); \
        let _ = advance_progress(&NO_PROGRESS, k, v, &[]); \
        let _ = RekeyLedger::parse(l); let _ = parse_keyset(k); \
        let _ = begin_rekey(k, &[], 0, false); }";
    let cases = std::iter::once(("control", control, "", "")).chain(CASES.iter().copied());
    for (name, body, expect, needle) in cases {
        let dir = work.join(name);
        std::fs::create_dir_all(dir.join("src")).unwrap();
        std::fs::write(
            dir.join("Cargo.toml"),
            format!(
                "[package]\nname = \"misuse-{}\"\nversion = \"0.0.0\"\nedition = \"2021\"\n\n[workspace]\n\n[dependencies]\nraven-crypto = {{ path = {:?} }}\nserde_json = \"1\"\n",
                name.replace('_', "-"),
                root.display().to_string()
            ),
        )
        .unwrap();
        std::fs::write(
            dir.join("src/lib.rs"),
            format!("#![allow(unused, dead_code)]\nuse raven_crypto::*;\n{body}\n"),
        )
        .unwrap();
        let out = Command::new(env!("CARGO"))
            .args(["check", "--offline", "--quiet", "--manifest-path"])
            .arg(dir.join("Cargo.toml"))
            .env("CARGO_TARGET_DIR", work.join("target"))
            .output()
            .expect("cargo");
        let stderr = String::from_utf8_lossy(&out.stderr);
        if expect.is_empty() {
            if !out.status.success() {
                failures.push(format!("{name}: the control case must compile:\n{stderr}"));
            }
        } else if out.status.success() {
            failures.push(format!("{name}: compiled, but the production API must refuse it"));
        } else if !stderr.contains(&format!("error[{expect}]")) || !stderr.contains(needle) {
            failures.push(format!("{name}: expected error[{expect}] mentioning {needle:?}, got:\n{stderr}"));
        }
    }
    println!("[misuse] {} refused at compile time, 1 control compiled", CASES.len());
    assert!(failures.is_empty(), "{}", failures.join("\n\n"));
}
