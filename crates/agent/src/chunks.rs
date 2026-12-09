//! Negotiated reply chunks; ordinary protocol-1 peers keep complete replies.
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::io::Write;
pub const CAPABILITY: &str = "transport.chunkedReplies.v1";
pub const ZLIB_CAPABILITY: &str = "transport.zlibReplies.v1";
/// Replies leave as raw frames: no base64, no JSON around each block. A frame whose length prefix
/// has its top bit set is one of these; see docs/WIRE.md.
pub const BINARY_CAPABILITY: &str = "transport.binaryReplies.v1";
pub const BINARY_FRAME: u32 = 0x8000_0000;
pub const BINARY_REPLY: u8 = 1;
pub const BINARY_BLOCK: usize = 32 * 1024;
/// With raw frames a reply is worth compressing long before it is worth cutting up.
pub const BINARY_ZLIB_FROM: usize = 1024;
pub const CHUNK_BYTES: usize = 16 * 1024;
pub const MAX_REPLY_BYTES: usize = 16 * 1024 * 1024;
pub const QUEUE_BYTES: usize = 32 * 1024 * 1024;

#[derive(Debug)]
pub struct ReplyChunks { id: Value, bytes: Vec<u8>, decoded_bytes: usize, zlib: bool, offset: usize }
impl ReplyChunks {
    pub fn with_zlib(reply: &Value, zlib: bool) -> anyhow::Result<Self> {
        Self::compressed(reply, zlib, 64 * 1024)
    }
    /// Compress a reply longer than `from` bytes when that saves an eighth of it.
    pub fn compressed(reply: &Value, zlib: bool, from: usize) -> anyhow::Result<Self> {
        let mut item = Self::new(reply)?;
        if zlib && item.bytes.len() > from {
            let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
            encoder.write_all(&item.bytes)?;
            let compressed = encoder.finish()?;
            if compressed.len() * 8 <= item.bytes.len() * 7 {
                item.bytes = compressed;
                item.zlib = true;
            }
        }
        Ok(item)
    }
    pub fn accounted_bytes(&self)->usize { self.decoded_bytes.max(self.bytes.len()) }
    pub fn new(reply: &Value) -> anyhow::Result<Self> {
        anyhow::ensure!(reply["id"].as_str().is_some_and(|id| !id.is_empty()&&id.len()<=128), "Invalid reply ID");
        // Stop serialization at the raw limit, before compression can disguise an oversized reply.
        let mut buffer = BoundedReply(Vec::new());
        serde_json::to_writer(&mut buffer, reply)?;
        let bytes = buffer.0;
        let decoded_bytes = bytes.len();
        Ok(Self{id:reply["id"].clone(),bytes,decoded_bytes,zlib:false,offset:0})
    }
    pub fn id(&self) -> &Value { &self.id }
    /// A complete legacy frame, prepared off the session loop and written in one operation.
    pub fn into_plain_frame(self) -> Vec<u8> {
        assert!(!self.zlib);
        let mut bytes = self.bytes;
        let len = bytes.len();
        bytes.resize(len + 4, 0);
        bytes.copy_within(..len, 4);
        bytes[..4].copy_from_slice(&(len as u32).to_be_bytes());
        bytes
    }
    pub fn bytes(&self)->usize{self.bytes.len()}
    pub fn next_frame(&mut self)->Option<Value>{
        if self.offset==self.bytes.len(){return None}
        let end=(self.offset+CHUNK_BYTES).min(self.bytes.len());
        let mut frame=json!({"method":"pocket/replyChunk","params":{"replyId":self.id,"sequence":self.offset/CHUNK_BYTES,"totalBytes":self.bytes.len(),"data":STANDARD.encode(&self.bytes[self.offset..end])}});
        if self.zlib {
            frame["params"]["encoding"] = json!("zlib");
            frame["params"]["decodedBytes"] = json!(self.decoded_bytes);
        }
        self.offset=end;Some(frame)
    }
    pub fn finished(&self)->bool{self.offset==self.bytes.len()}
    pub fn zlib(&self)->bool{self.zlib}
    /// The next block as a complete raw frame: prefix with the top bit set, then kind, the reply's
    /// ID (one length byte), flags (1 = zlib), sequence, the stream's length, the reply's own
    /// length, and the block. Integers are big-endian u32.
    pub fn next_binary_frame(&mut self)->Option<Vec<u8>>{
        if self.offset==self.bytes.len(){return None}
        let id=self.id.as_str()?.as_bytes();
        let end=(self.offset+BINARY_BLOCK).min(self.bytes.len());
        let body=1+1+id.len()+1+12+(end-self.offset);
        let mut frame=Vec::with_capacity(4+body);
        frame.extend_from_slice(&(BINARY_FRAME|body as u32).to_be_bytes());
        frame.push(BINARY_REPLY);frame.push(id.len() as u8);frame.extend_from_slice(id);
        frame.push(u8::from(self.zlib));
        frame.extend_from_slice(&((self.offset/BINARY_BLOCK) as u32).to_be_bytes());
        frame.extend_from_slice(&(self.bytes.len() as u32).to_be_bytes());
        frame.extend_from_slice(&(self.decoded_bytes as u32).to_be_bytes());
        frame.extend_from_slice(&self.bytes[self.offset..end]);
        self.offset=end;Some(frame)
    }
}

struct BoundedReply(Vec<u8>);
impl Write for BoundedReply {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        if bytes.len() > MAX_REPLY_BYTES - self.0.len() {
            return Err(std::io::Error::other("Reply exceeds chunk limit"));
        }
        self.0.extend_from_slice(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
}

#[cfg(test)]mod tests {
    use super::*;
    use std::io::Read;

    fn decode(chunks: &mut ReplyChunks, encoded: bool, expected: &Value) {
        let raw=serde_json::to_vec(expected).unwrap();
        let total=chunks.bytes();let mut joined=Vec::new();let mut sequence=0;
        while let Some(frame)=chunks.next_frame() {
            let p=&frame["params"];
            assert_eq!(p["replyId"],expected["id"]);assert_eq!(p["sequence"],sequence);
            assert_eq!(p["totalBytes"],total);
            if encoded {assert_eq!(p["encoding"],"zlib");assert_eq!(p["decodedBytes"],raw.len());}
            else {assert!(p.get("encoding").is_none());assert!(p.get("decodedBytes").is_none());}
            let bytes=STANDARD.decode(p["data"].as_str().unwrap()).unwrap();
            assert!(bytes.len()<=CHUNK_BYTES);joined.extend(bytes);sequence+=1;
        }
        assert_eq!(joined.len(),total);
        if encoded {let mut bytes=Vec::new();flate2::read::ZlibDecoder::new(joined.as_slice()).read_to_end(&mut bytes).unwrap();joined=bytes;}
        assert_eq!(joined,raw);assert!(chunks.finished());
    }
    pub(super) fn synthetic_reply() -> Value {
        // Deterministic ASCII/Unicode content, with enough variety for multiple zlib frames.
        let mut seed=0x1234_5678u32;
        let alphabet=b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
        let noise=(0..120_000).map(|_| {seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;alphabet[seed as usize%alphabet.len()] as char}).collect::<String>();
        json!({"id":"zlib-interop","result":{"text":format!("合成测试🚀\n{}",noise.repeat(3))}})
    }
    #[test]
    #[ignore = "Set POCKET_ZLIB_FIXTURE_OUT to export synthetic Android interop data"]
    fn export_zlib_interop_fixture() {
        let reply = synthetic_reply();
        let mut encoded = ReplyChunks::with_zlib(&reply, true).unwrap();
        let mut frames = Vec::new();
        while let Some(frame) = encoded.next_frame() { frames.push(frame); }
        assert!(frames.len() > 1);
        assert_eq!(frames[0]["params"]["encoding"], "zlib");
        let path = std::env::var_os("POCKET_ZLIB_FIXTURE_OUT").expect("fixture output required");
        std::fs::write(path, serde_json::to_vec_pretty(&json!({
            "description":"Synthetic UTF-8 reply generated by pocket-agent; no captured history",
            "reply":reply,"frames":frames
        })).unwrap()).unwrap();
    }
    #[test] fn zlib_roundtrip_headers_and_original_queue_charge() {
        let reply=synthetic_reply();let original=serde_json::to_vec(&reply).unwrap().len();
        let mut chunks=ReplyChunks::with_zlib(&reply,true).unwrap();
        assert!(chunks.bytes()<=original-original/8,"large compressible reply must be compressed");
        assert!(chunks.bytes()>CHUNK_BYTES,"fixture exercises multiple frames");
        assert_eq!(chunks.accounted_bytes(),original);
        decode(&mut chunks,true,&reply);
    }
    #[test] fn legacy_small_and_low_savings_keep_exact_old_frames() {
        let large=synthetic_reply();
        decode(&mut ReplyChunks::with_zlib(&large,false).unwrap(),false,&large);
        let small=json!({"id":"small","result":"x".repeat(64*1024-26)});
        assert!(serde_json::to_vec(&small).unwrap().len()<=64*1024);
        decode(&mut ReplyChunks::with_zlib(&small,true).unwrap(),false,&small);
        // Mixed UTF-8 widths resist compression better than a base64/ASCII alphabet.
        let mut seed=42u32;
        let text=(0..100_000).map(|_| {seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;
            let kind=seed%100;seed=seed.wrapping_mul(1664525).wrapping_add(1013904223);
            let point=if kind<80 {32+seed%95} else if kind<94 {0x80+seed%(0x800-0x80)}
                else if kind<99 {let v=0x800+seed%(0x10000-0x800);if (0xD800..=0xDFFF).contains(&v){0xE000}else{v}}
                else {0x10000+seed%0xF0000};
            char::from_u32(point).unwrap()}).collect::<String>();
        let noise=json!({"id":"noise","result":text});
        decode(&mut ReplyChunks::with_zlib(&noise,true).unwrap(),false,&noise);
    }
    #[test] fn zlib_never_bypasses_original_json_limit() {
        let overhead=serde_json::to_vec(&json!({"id":"edge","result":""})).unwrap().len();
        let exact=json!({"id":"edge","result":"x".repeat(MAX_REPLY_BYTES-overhead)});
        let mut chunks=ReplyChunks::with_zlib(&exact,true).unwrap();
        assert_eq!(chunks.accounted_bytes(),MAX_REPLY_BYTES);
        decode(&mut chunks,true,&exact);
        assert!(ReplyChunks::with_zlib(&json!({"id":"edge","result":"x".repeat(MAX_REPLY_BYTES-overhead+1)}),true).is_err());
    }
    #[test]fn chunks_reassemble_unicode_and_keep_reply_identity(){
        let reply=json!({"id":"r","result":{"text":"测试🚀".repeat(8000)}});
        let mut chunks=ReplyChunks::new(&reply).unwrap();let mut bytes=vec![];let mut sequence=0;
        while let Some(frame)=chunks.next_frame(){let p=&frame["params"];assert_eq!(p["replyId"],"r");assert_eq!(p["sequence"],sequence);let decoded=STANDARD.decode(p["data"].as_str().unwrap()).unwrap();assert!(decoded.len()<=CHUNK_BYTES);bytes.extend(decoded);sequence+=1;}
        assert!(sequence>1);assert!(chunks.finished());assert_eq!(serde_json::from_slice::<Value>(&bytes).unwrap(),reply);
    }
    fn decode_binary(chunks:&mut ReplyChunks,expected:&Value)->usize {
        let raw=serde_json::to_vec(expected).unwrap();let id=expected["id"].as_str().unwrap().as_bytes();
        let total=chunks.bytes();let zlib=chunks.zlib();let mut joined=Vec::new();let mut sequence=0u32;let mut wire=0;
        while let Some(frame)=chunks.next_binary_frame() {
            wire+=frame.len();
            let prefix=u32::from_be_bytes(frame[..4].try_into().unwrap());
            assert_eq!(prefix&BINARY_FRAME,BINARY_FRAME);assert_eq!((prefix&!BINARY_FRAME) as usize,frame.len()-4);
            let body=&frame[4..];assert_eq!(body[0],BINARY_REPLY);assert_eq!(body[1] as usize,id.len());
            assert_eq!(&body[2..2+id.len()],id);let rest=&body[2+id.len()..];
            assert_eq!(rest[0],u8::from(zlib));
            assert_eq!(u32::from_be_bytes(rest[1..5].try_into().unwrap()),sequence);
            assert_eq!(u32::from_be_bytes(rest[5..9].try_into().unwrap()) as usize,total);
            assert_eq!(u32::from_be_bytes(rest[9..13].try_into().unwrap()) as usize,raw.len());
            assert!(rest.len()-13<=BINARY_BLOCK);joined.extend_from_slice(&rest[13..]);sequence+=1;
        }
        assert_eq!(joined.len(),total);
        if zlib {let mut bytes=Vec::new();flate2::read::ZlibDecoder::new(joined.as_slice()).read_to_end(&mut bytes).unwrap();joined=bytes;}
        assert_eq!(joined,raw);assert!(chunks.finished());wire
    }
    #[test] fn binary_frames_carry_the_reply_without_base64_and_compress_small_replies() {
        let large=synthetic_reply();
        let mut encoded=ReplyChunks::with_zlib(&large,true).unwrap();
        let mut json_wire=0;while let Some(frame)=encoded.next_frame(){json_wire+=serde_json::to_vec(&frame).unwrap().len()+4;}
        let binary_wire=decode_binary(&mut ReplyChunks::compressed(&large,true,BINARY_ZLIB_FROM).unwrap(),&large);
        assert!(binary_wire*4<json_wire*3+4096,"raw frames must drop the base64 third: {binary_wire} vs {json_wire}");
        // A reply of a few KiB is never compressed for the JSON chunks; it is for raw frames.
        let small=json!({"id":"small","result":{"rows":(0..200).map(|i|json!({"id":format!("thread-{i}"),"name":"对话","status":"idle"})).collect::<Vec<_>>()}});
        let mut item=ReplyChunks::compressed(&small,true,BINARY_ZLIB_FROM).unwrap();
        assert!(item.zlib()&&item.bytes()*2<item.accounted_bytes());
        decode_binary(&mut item,&small);
        let mut plain=ReplyChunks::compressed(&small,false,BINARY_ZLIB_FROM).unwrap();
        assert!(!plain.zlib());decode_binary(&mut plain,&small);
    }
    #[test] fn export_binary_interop_fixture() {
        // Synthetic frames for the Android decoder's test; written only when asked.
        let Some(path)=std::env::var_os("POCKET_BINARY_FIXTURE_OUT") else {return};
        let reply=synthetic_reply();
        let mut item=ReplyChunks::compressed(&reply,true,BINARY_ZLIB_FROM).unwrap();
        let mut frames=Vec::new();while let Some(frame)=item.next_binary_frame(){frames.push(STANDARD.encode(frame));}
        std::fs::write(path,serde_json::to_vec(&json!({"description":"Synthetic reply as raw frames, generated by pocket-agent","reply":reply,"frames":frames})).unwrap()).unwrap();
    }
    #[test]fn oversized_or_unbound_reply_never_enters_queue(){
        assert!(ReplyChunks::new(&json!({"result":{}})).is_err());
        assert!(ReplyChunks::new(&json!({"id":"r","result":"x".repeat(MAX_REPLY_BYTES)})).is_err());
    }
}
