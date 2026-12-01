use crate::{PocketWireError, Result};
use base64::Engine;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
pub const CAPABILITY: &str = "transport.chunkedReplies.v1";
pub const METHOD: &str = "pocket/replyChunk";
const BLOCK: usize = 16384;
const MAX: usize = 16 * 1024 * 1024;
#[derive(Default)]
pub struct Chunks {
    items: HashMap<String, Assembly>,
    reserved: usize,
}
struct Assembly {
    total: usize,
    sequence: u64,
    bytes: Vec<u8>,
}
fn invalid() -> PocketWireError {
    PocketWireError::Protocol {
        code: "invalid_reply".into(),
    }
}
impl Chunks {
    pub fn retain(&mut self, expected: &HashSet<String>) {
        self.items.retain(|id, a| {
            if expected.contains(id) {
                true
            } else {
                self.reserved -= a.total;
                false
            }
        });
    }
    pub fn accept(&mut self, value: &Value, expected: &HashSet<String>) -> Result<Option<Value>> {
        self.retain(expected);
        let p = value
            .get("params")
            .and_then(Value::as_object)
            .ok_or_else(invalid)?;
        let id = p
            .get("replyId")
            .and_then(Value::as_str)
            .filter(|v| !v.is_empty() && v.len() <= 128)
            .ok_or_else(invalid)?;
        if !expected.contains(id) {
            return Ok(None);
        }
        let total = p
            .get("totalBytes")
            .and_then(Value::as_u64)
            .filter(|v| *v > 0 && *v <= MAX as u64)
            .ok_or_else(invalid)? as usize;
        let sequence = p
            .get("sequence")
            .and_then(Value::as_u64)
            .ok_or_else(invalid)?;
        let encoded = p
            .get("data")
            .and_then(Value::as_str)
            .filter(|s| s.len() <= BLOCK.div_ceil(3) * 4)
            .ok_or_else(invalid)?;
        let data = base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .map_err(|_| invalid())?;
        if !self.items.contains_key(id) {
            if sequence != 0 || self.reserved + total > 2 * MAX || self.items.len() >= 16 {
                return Err(invalid());
            }
            self.reserved += total;
            self.items.insert(
                id.into(),
                Assembly {
                    total,
                    sequence: 0,
                    bytes: Vec::new(),
                },
            );
        }
        let a = self.items.get_mut(id).unwrap();
        if a.total != total
            || a.sequence != sequence
            || data.len() != BLOCK.min(total - a.bytes.len())
        {
            return Err(invalid());
        }
        a.bytes.extend(data);
        a.sequence += 1;
        if a.bytes.len() != total {
            return Ok(None);
        }
        let a = self.items.remove(id).unwrap();
        self.reserved -= total;
        std::str::from_utf8(&a.bytes).map_err(|_| invalid())?;
        let reply: Value = serde_json::from_slice(&a.bytes).map_err(|_| invalid())?;
        if !reply.is_object()
            || reply["id"].as_str() != Some(id)
            || reply.get("method").is_some()
            || reply.get("result").is_some() == reply.get("error").is_some()
        {
            return Err(invalid());
        }
        Ok(Some(reply))
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn chunk(id: &str, sequence: u64, total: usize, data: &[u8]) -> Value {
        json!({"method":METHOD,"params":{"replyId":id,"sequence":sequence,"totalBytes":total,"data":base64::engine::general_purpose::STANDARD.encode(data)}})
    }
    #[test]
    fn ordered_and_late_replies() {
        let bytes = serde_json::to_vec(&json!({"id":"one","result":"x".repeat(BLOCK*2)})).unwrap();
        let expected = HashSet::from(["one".into()]);
        let mut c = Chunks::default();
        for (n, b) in bytes.chunks(BLOCK).enumerate() {
            let reply = c
                .accept(&chunk("one", n as u64, bytes.len(), b), &expected)
                .unwrap();
            assert_eq!(reply.is_some(), (n + 1) * BLOCK >= bytes.len());
        }
        assert!(
            c.accept(&chunk("old", 0, 3, b"bad"), &expected)
                .unwrap()
                .is_none()
        );
    }
    #[test]
    fn sequence_and_identity_fail_closed() {
        let mut c = Chunks::default();
        let expected = HashSet::from(["one".into()]);
        assert!(c.accept(&chunk("one", 1, 2, b"{}"), &expected).is_err());
        let data = br#"{"id":"two","result":{}}"#;
        assert!(
            c.accept(&chunk("one", 0, data.len(), data), &expected)
                .is_err()
        );
    }
}
