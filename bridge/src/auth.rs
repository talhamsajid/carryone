use axum::http::{header, HeaderMap};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;

pub fn constant_time_token_eq(provided: &str, expected: &str) -> bool {
    if provided.is_empty() || expected.is_empty() {
        return false;
    }
    let provided_digest = Sha256::digest(provided.as_bytes());
    let expected_digest = Sha256::digest(expected.as_bytes());
    bool::from(provided_digest.ct_eq(&expected_digest))
}

pub fn extract_bearer_token(headers: &HeaderMap) -> Option<&str> {
    let raw = headers.get(header::AUTHORIZATION)?.to_str().ok()?.trim();
    let (scheme, token) = raw.split_once(' ')?;
    if !scheme.eq_ignore_ascii_case("bearer") {
        return None;
    }
    let trimmed = token.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_comparison_rejects_empty_and_mismatches() {
        assert!(!constant_time_token_eq("", ""));
        assert!(!constant_time_token_eq("", "abc"));
        assert!(!constant_time_token_eq("abc", ""));
        assert!(!constant_time_token_eq("abc", "abcd"));
        assert!(constant_time_token_eq("secret-token-value", "secret-token-value"));
    }

    #[test]
    fn bearer_extraction_handles_case_and_empty() {
        let mut headers = HeaderMap::new();
        assert_eq!(extract_bearer_token(&headers), None);
        headers.insert(header::AUTHORIZATION, "Basic xyz".parse().unwrap());
        assert_eq!(extract_bearer_token(&headers), None);
        headers.insert(header::AUTHORIZATION, "Bearer ".parse().unwrap());
        assert_eq!(extract_bearer_token(&headers), None);
        headers.insert(header::AUTHORIZATION, "bearer my-token-123".parse().unwrap());
        assert_eq!(extract_bearer_token(&headers), Some("my-token-123"));
    }
}
