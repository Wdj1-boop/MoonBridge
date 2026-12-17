///| Explicit P0 port boundaries. Production transports, crypto, KMS, Unicode
///| normalization and durable storage must be injected through these traits.

///|
pub(open) trait Clock {
  fn now_ms(Self) -> Int64
}

///|
pub struct FakeClock {
  mut value_ms : Int64
}

///|
pub fn FakeClock::new(start_ms : Int64) -> FakeClock {
  { value_ms: start_ms }
}

///|
pub fn FakeClock::advance(self : FakeClock, delta_ms : Int64) -> Unit {
  self.value_ms = self.value_ms + delta_ms
}

///|
pub impl Clock for FakeClock with fn now_ms(self : FakeClock) -> Int64 {
  self.value_ms
}

///|
pub(open) trait IdGen {
  fn next_id(Self, String) -> String
}

///|
pub struct SeqIdGen {
  mut next : Int64
}

///|
pub fn SeqIdGen::new() -> SeqIdGen {
  { next: 0L }
}

///|
pub impl IdGen for SeqIdGen with fn next_id(self : SeqIdGen, prefix : String) -> String {
  self.next = self.next + 1L
  prefix + self.next.to_string()
}

///|
pub(open) trait Rng {
  fn next_u64(Self) -> UInt64
}

///|
pub struct DeterministicRng {
  mut state : UInt64
}

///|
pub fn DeterministicRng::new(seed : UInt64) -> DeterministicRng {
  let nonzero = if seed == 0UL { 0x9E3779B97F4A7C15UL } else { seed }
  { state: nonzero }
}

///|
pub impl Rng for DeterministicRng with fn next_u64(self : DeterministicRng) -> UInt64 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 7)
  x = x ^ (x << 17)
  self.state = x
  x
}

///|
pub(open) trait Hasher {
  fn digest(Self, BytesView) -> String
}

///|
/// Deterministic P0 test hasher. It is explicitly non-cryptographic and must
/// be replaced by a vetted SHA-256/HMAC port before any production use.
pub struct Fnv1a64Hasher {
  seed : UInt64
}

///|
pub fn Fnv1a64Hasher::new(seed? : UInt64) -> Fnv1a64Hasher {
  { seed: seed.unwrap_or(0UL) }
}

///|
pub impl Hasher for Fnv1a64Hasher with fn digest(self : Fnv1a64Hasher, bytes : BytesView) -> String {
  let mut hash = 14695981039346656037UL ^ self.seed
  for byte in bytes {
    hash = (hash ^ byte.to_uint64()) * 1099511628211UL
  }
  let raw = @buffer.Buffer::Buffer(capacity=8)
  raw.write_uint64_be(hash)
  "p0-fnv1a64:" + @hex.encode(raw.to_bytes())
}

///|
pub(open) trait Signer {
  fn sign(Self, BytesView) -> String
  fn verify(Self, BytesView, String) -> Bool
}

///|
/// P0 deterministic signature double. It proves only port wiring, not
/// authenticity, and must be replaced by a KMS/HSM signing port in production.
pub struct FakeSigner[H] {
  hasher : H
}

///|
pub fn[H] FakeSigner::new(hasher : H) -> FakeSigner[H] {
  { hasher, }
}

///|
pub impl[H : Hasher] Signer for FakeSigner[H] with fn sign(self : FakeSigner[H], bytes : BytesView) -> String {
  "p0-fake-sig:" + self.hasher.digest(bytes)
}

///|
pub impl[H : Hasher] Signer for FakeSigner[H] with fn verify(
  self : FakeSigner[H],
  bytes : BytesView,
  signature : String,
) -> Bool {
  signature == "p0-fake-sig:" + self.hasher.digest(bytes)
}

///|
pub(open) trait NormalizerPort {
  fn normalize(Self, String) -> Result[String, ErrorCode]
}

///|
/// Restricted ASCII normalizer for deterministic P0 tests. It performs no
/// Unicode composition; callers must inject a vetted full Unicode NFC port
/// before accepting arbitrary Unicode business text.
pub struct AsciiNfcNormalizer {
  marker : Int
}

///|
pub fn AsciiNfcNormalizer::new() -> AsciiNfcNormalizer {
  { marker: 0 }
}

///|
pub impl NormalizerPort for AsciiNfcNormalizer with fn normalize(
  self : AsciiNfcNormalizer,
  value : String,
) -> Result[String, ErrorCode] {
  ignore(self)
  for ch in value.iter() {
    if ch.to_int() >= 128 {
      return Err(SCHEMA_INVALID)
    }
  }
  Ok(value)
}

///|
pub(all) struct HttpRequest {
  http_method : String
  path : String
  capability : String
  operation_id : String
  idempotency_key : String
  dry_run_id : String
  expected_version : Int64
  fence_token : Int64
  approval_id : String?
  row_policy_ref : String
  tenant : String
  user_id : String
  body_json : String
  trace_id : String
}

///|
pub(all) struct HttpReply {
  status : Int
  body : String
}

///|
pub(all) enum HttpFailure {
  Timeout
  ConnectionReset
  Unavailable
}

///|
pub(open) trait HttpPort {
  fn call(Self, HttpRequest) -> Result[HttpReply, HttpFailure]
}
