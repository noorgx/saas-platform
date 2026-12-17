//! API key format and verification. A key is `prefix.secret`; only the SHA-256 of the whole key is
//! stored. The prefix indexes the row; the secret is compared in constant time. The plaintext key is
//! shown to the tenant once at creation and never stored.
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

pub struct Parsed<'a> {
    pub prefix: &'a str,
    pub full: &'a str,
}

/// Split `sk_<prefix>.<secret>` into the prefix to look up and the full string to hash.
pub fn parse(key: &str) -> Option<Parsed<'_>> {
    let (prefix, _secret) = key.split_once('.')?;
    if !prefix.starts_with("sk_") || prefix.len() < 6 {
        return None;
    }
    Some(Parsed { prefix, full: key })
}

pub fn hash(key: &str) -> String {
    hex::encode(Sha256::digest(key.as_bytes()))
}

/// Constant-time check of a presented key against the stored hash.
pub fn verify(full_key: &str, stored_hash: &str) -> bool {
    let got = hash(full_key);
    got.as_bytes().ct_eq(stored_hash.as_bytes()).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_and_verify_roundtrip() {
        let key = "sk_ab12cd34.secretvalue0000";
        let p = parse(key).unwrap();
        assert_eq!(p.prefix, "sk_ab12cd34");
        let h = hash(key);
        assert!(verify(key, &h));
        assert!(!verify("sk_ab12cd34.wrong", &h));
        assert!(parse("noprefix").is_none());
        assert!(parse("sk_x.y").is_none()); // prefix too short
    }
}
