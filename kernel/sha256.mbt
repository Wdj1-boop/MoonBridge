///|
/// SHA-256 (FIPS 180-4) used by the native backend to verify RS256 OIDC/JWT
/// signatures and to compute digests without shelling out or linking an
/// external crypto library.

///|
fn sha256_rotr(x : UInt, n : Int32) -> UInt {
  if n == 0 {
    x
  } else {
    (x >> n) | (x << (32 - n))
  }
}

///|
/// Round constants (first 32 bits of the fractional parts of the cube roots of
/// the first 64 primes) and initial hash values, shared read-only across calls.
let sha256_k : ReadOnlyArray[UInt] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U,
  0x923f82a4U, 0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U,
  0x72be5d74U, 0x80deb1feU, 0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U,
  0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU, 0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU,
  0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U, 0xc6e00bf3U, 0xd5a79147U,
  0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU, 0x53380d13U,
  0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
  0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U,
  0x19a4c116U, 0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU,
  0x5b9cca4fU, 0x682e6ff3U, 0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U,
  0x90befffaU, 0xa4506cebU, 0xbef9a3f7U, 0xc67178f2U,
]

///|
let sha256_initial_h : ReadOnlyArray[UInt] = [
  0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU, 0x510e527fU, 0x9b05688cU,
  0x1f83d9abU, 0x5be0cd19U,
]

///|
fn sha256_word_be(data : BytesView, offset : Int) -> UInt {
  (((data[offset].to_int() & 0xFF) << 24) |
    ((data[offset + 1].to_int() & 0xFF) << 16) |
    ((data[offset + 2].to_int() & 0xFF) << 8) |
    (data[offset + 3].to_int() & 0xFF)).reinterpret_as_uint()
}

///|
fn sha256_tail_word_be(data : FixedArray[Byte], offset : Int) -> UInt {
  (((data[offset].to_int() & 0xFF) << 24) |
    ((data[offset + 1].to_int() & 0xFF) << 16) |
    ((data[offset + 2].to_int() & 0xFF) << 8) |
    (data[offset + 3].to_int() & 0xFF)).reinterpret_as_uint()
}

///|
fn sha256_compress_words(w : FixedArray[UInt], h : FixedArray[UInt]) -> Unit {
  for i in 16..<64 {
    let s0 = sha256_rotr(w[i - 15], 7) ^
      sha256_rotr(w[i - 15], 18) ^
      (w[i - 15] >> 3)
    let s1 = sha256_rotr(w[i - 2], 17) ^
      sha256_rotr(w[i - 2], 19) ^
      (w[i - 2] >> 10)
    w[i] = w[i - 16] + s0 + w[i - 7] + s1
  }
  let mut a = h[0]
  let mut b = h[1]
  let mut c = h[2]
  let mut d = h[3]
  let mut e = h[4]
  let mut f = h[5]
  let mut g = h[6]
  let mut hh = h[7]
  for i in 0..<64 {
    let s1 = sha256_rotr(e, 6) ^ sha256_rotr(e, 11) ^ sha256_rotr(e, 25)
    let ch = (e & f) ^ (e.lnot() & g)
    let t1 = hh + s1 + ch + sha256_k[i] + w[i]
    let s0 = sha256_rotr(a, 2) ^ sha256_rotr(a, 13) ^ sha256_rotr(a, 22)
    let maj = (a & b) ^ (a & c) ^ (b & c)
    let t2 = s0 + maj
    hh = g
    g = f
    f = e
    e = d + t1
    d = c
    c = b
    b = a
    a = t1 + t2
  }
  h[0] = h[0] + a
  h[1] = h[1] + b
  h[2] = h[2] + c
  h[3] = h[3] + d
  h[4] = h[4] + e
  h[5] = h[5] + f
  h[6] = h[6] + g
  h[7] = h[7] + hh
}

///|
fn sha256_compress_view(
  data : BytesView,
  offset : Int,
  w : FixedArray[UInt],
  h : FixedArray[UInt],
) -> Unit {
  for i in 0..<16 {
    w[i] = sha256_word_be(data, offset + i * 4)
  }
  sha256_compress_words(w, h)
}

///|
fn sha256_compress_tail(
  data : FixedArray[Byte],
  offset : Int,
  w : FixedArray[UInt],
  h : FixedArray[UInt],
) -> Unit {
  for i in 0..<16 {
    w[i] = sha256_tail_word_be(data, offset + i * 4)
  }
  sha256_compress_words(w, h)
}

///|
/// SHA-256 digest of `data`, 32 bytes big-endian.
///
/// Full 64-byte blocks are compressed directly from the input view and the
/// padding tail is built in one small block buffer, so hashing multi-megabyte
/// payloads (MinIO upload/signing of report exports) does not copy the whole
/// input or allocate per-block scratch arrays.
pub fn sha256_digest(data : BytesView) -> Bytes {
  let length = data.length()
  let h : FixedArray[UInt] = FixedArray::make(8, 0U)
  for i in 0..<8 {
    h[i] = sha256_initial_h[i]
  }
  let w : FixedArray[UInt] = FixedArray::make(64, 0U)
  let full_blocks = length / 64
  for block in 0..<full_blocks {
    sha256_compress_view(data, block * 64, w, h)
  }
  let rem = length % 64
  let tail_len = if rem <= 55 { 64 } else { 128 }
  let tail : FixedArray[Byte] = FixedArray::make(tail_len, 0L.to_byte())
  let base = full_blocks * 64
  for i in 0..<rem {
    tail[i] = data[base + i]
  }
  tail[rem] = 128L.to_byte()
  let bits = length.to_int64() * 8L
  for i in 0..<8 {
    tail[tail_len - 8 + i] = ((bits >> (56 - i * 8)) & 0xFFL).to_byte()
  }
  sha256_compress_tail(tail, 0, w, h)
  if tail_len == 128 {
    sha256_compress_tail(tail, 64, w, h)
  }
  let out : Array[Byte] = Array::make(32, 0L.to_byte())
  let mask = 0xFFU
  for i in 0..<8 {
    let value = h[i]
    for j in 0..<4 {
      let shift = 24 - j * 8
      out[i * 4 + j] = ((value >> shift) & mask).to_byte()
    }
  }
  Bytes::from_array(out)
}

///|
/// Lowercase hexadecimal SHA-256 digest of `data`.
pub fn sha256_hex(data : BytesView) -> String {
  @hex.encode(sha256_digest(data)[:])
}
