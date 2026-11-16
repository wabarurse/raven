#![allow(dead_code)]
use std::path::PathBuf;

use raven_crypto::bytes::from_hex;
use raven_crypto::{BlobKind, BlobRef, CryptoError, ItemType, Result};
use serde_json::Value;

pub fn vectors(name: &str) -> Value {
    let p = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../vectors").join(name);
    serde_json::from_str(&std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {e}", p.display())))
        .unwrap()
}

pub fn s<'a>(v: &'a Value, k: &str) -> &'a str {
    v[k].as_str().unwrap_or_else(|| panic!("{k} is not a string in {v}"))
}

pub fn hex(v: &Value, k: &str) -> Vec<u8> {
    from_hex(s(v, k)).unwrap()
}

pub fn arr<const N: usize>(v: &Value, k: &str) -> [u8; N] {
    hex(v, k).try_into().unwrap()
}

pub fn list<'a>(v: &'a Value, k: &str) -> &'a Vec<Value> {
    v[k].as_array().unwrap_or_else(|| panic!("{k} is not an array"))
}

/// The error code of a result, or "no error".
pub fn code<T>(r: Result<T>) -> String {
    match r {
        Ok(_) => "no error".into(),
        Err(e) => e.code().as_str().into(),
    }
}

pub fn err_code(e: &CryptoError) -> String {
    e.code().as_str().into()
}

pub fn pattern(n: usize) -> Vec<u8> {
    (0..n).map(|j| (j % 251) as u8).collect()
}

pub fn blob_ref(v: &Value) -> Result<BlobRef> {
    Ok(BlobRef::new(
        ItemType::parse(s(v, "type"))?,
        s(v, "itemId"),
        s(v, "blobId"),
        BlobKind::parse(s(v, "kind"))?,
    ))
}

/// Runs every case, collects failures, and asserts all passed (so one bad vector doesn't hide the rest).
pub struct Cases {
    pub name: &'static str,
    pub run: usize,
    pub failures: Vec<String>,
}

impl Cases {
    pub fn new(name: &'static str) -> Cases {
        Cases { name, run: 0, failures: vec![] }
    }
    pub fn check(&mut self, label: &str, ok: bool, detail: impl FnOnce() -> String) {
        self.run += 1;
        if !ok {
            self.failures.push(format!("{label}: {}", detail()));
        }
    }
    pub fn eq<T: PartialEq + std::fmt::Debug>(&mut self, label: &str, got: T, want: T) {
        self.run += 1;
        if got != want {
            self.failures.push(format!("{label}: got {got:?}, want {want:?}"));
        }
    }
    pub fn done(self) {
        println!("[vectors] {}: {} cases", self.name, self.run);
        assert!(
            self.failures.is_empty(),
            "{} failures in {}:\n{}",
            self.failures.len(),
            self.name,
            self.failures.join("\n")
        );
    }
}
