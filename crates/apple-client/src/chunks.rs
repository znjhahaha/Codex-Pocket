use crate::{PocketWireError, Result};
use base64::Engine;
use flate2::{Decompress, FlushDecompress, Status};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
pub const CAPABILITY: &str = "transport.chunkedReplies.v1";
pub const ZLIB_CAPABILITY: &str = "transport.zlibReplies.v1";
pub const METHOD: &str = "pocket/replyChunk";
const BLOCK: usize = 16384;
const MAX: usize = 16 * 1024 * 1024;
#[derive(Default)]
pub struct Chunks {
    items: HashMap<String, Assembly>,
    reserved: usize,
    zlib: bool,
}
struct Assembly {
    total: usize,
    decoded: usize,
    received: usize,
    sequence: u64,
    bytes: Vec<u8>,
    inflater: Option<Decompress>,
}
fn invalid() -> PocketWireError {
    PocketWireError::Protocol {
        code: "invalid_reply".into(),
    }
}
impl Chunks {
    pub fn set_zlib(&mut self, enabled: bool) { self.zlib = enabled; }
    pub fn retain(&mut self, expected: &HashSet<String>) {
        self.items.retain(|id, a| {
            if expected.contains(id) {
                true
            } else {
                self.reserved -= a.reservation();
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
        let compressed = match p.get("encoding") {
            None => false,
            Some(Value::String(encoding)) if encoding == "zlib" && self.zlib => true,
            _ => return Err(invalid()),
        };
        let decoded = if compressed {
            p.get("decodedBytes").and_then(Value::as_u64)
                .filter(|n| *n > 0 && *n <= MAX as u64).ok_or_else(invalid)? as usize
        } else {
            if p.contains_key("decodedBytes") { return Err(invalid()); }
            total
        };
        let encoded = p
            .get("data")
            .and_then(Value::as_str)
            .filter(|s| s.len() <= BLOCK.div_ceil(3) * 4)
            .ok_or_else(invalid)?;
        let data = base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .map_err(|_| invalid())?;
        if !self.items.contains_key(id) {
            let reservation = total.max(decoded);
            if sequence != 0 || self.reserved + reservation > 2 * MAX || self.items.len() >= 16
                || data.len() != BLOCK.min(total) {
                return Err(invalid());
            }
            // One decoded buffer; compressed bytes are consumed a block at a time.
            // Exact reservation avoids Vec growth temporarily exceeding the byte budget.
            let mut bytes = Vec::new();
            bytes.try_reserve_exact(decoded).map_err(|_| invalid())?;
            self.reserved += reservation;
            self.items.insert(
                id.into(),
                Assembly {
                    total,
                    decoded,
                    received: 0,
                    sequence: 0,
                    bytes,
                    inflater: compressed.then(|| Decompress::new(true)),
                },
            );
        }
        let a = self.items.get_mut(id).unwrap();
        if a.total != total
            || a.decoded != decoded
            || a.inflater.is_some() != compressed
            || a.sequence != sequence
            || data.len() != BLOCK.min(total - a.received)
        {
            return Err(invalid());
        }
        let finished = a.append(&data)?;
        a.sequence += 1;
        if !finished {
            return Ok(None);
        }
        let a = self.items.remove(id).unwrap();
        self.reserved -= a.reservation();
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
impl Assembly {
    fn reservation(&self) -> usize { self.total.max(self.decoded) }

    fn append(&mut self, data: &[u8]) -> Result<bool> {
        self.received += data.len();
        let final_block = self.received == self.total;
        let Some(inflater) = &mut self.inflater else {
            self.bytes.extend_from_slice(data);
            return Ok(final_block);
        };
        let mut offset = 0;
        let mut output = [0; BLOCK];
        loop {
            let before_in = inflater.total_in();
            let before_out = inflater.total_out();
            // A single extra output byte detects an understated decodedBytes even
            // when the declared buffer is full and only the checksum should remain.
            let available = (self.decoded - self.bytes.len() + 1).min(BLOCK);
            let status = inflater.decompress(&data[offset..], &mut output[..available], FlushDecompress::None)
                .map_err(|_| invalid())?;
            let consumed = (inflater.total_in() - before_in) as usize;
            let produced = (inflater.total_out() - before_out) as usize;
            offset += consumed;
            if produced > self.decoded - self.bytes.len() { return Err(invalid()); }
            self.bytes.extend_from_slice(&output[..produced]);
            if status == Status::StreamEnd {
                // StreamEnd also verifies Adler-32. Require exactly one complete
                // stream, its full wire length, and its declared decoded length.
                if !final_block || offset != data.len() || self.bytes.len() != self.decoded {
                    return Err(invalid());
                }
                return Ok(true);
            }
            if consumed == 0 && produced == 0 {
                if offset != data.len() || final_block { return Err(invalid()); }
                return Ok(false);
            }
        }
    }
}
#[cfg(test)]
#[path = "chunks/zlib_tests.rs"]
mod zlib_tests;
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
