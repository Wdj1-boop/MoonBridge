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
fn sha256_word_be(data : Array[Byte], offset : Int) -> UInt {
  let mut value = 0L
  for i in 0..<4 {
    value = (value << 8) | data[offset + i].to_int().to_int64()
  }
  value.to_uint()
}

///|
/// SHA-256 digest of `data`, 32 bytes big-endian.
pub fn sha256_digest(data : BytesView) -> Bytes {
  let raw : Array[Int64] = [
    0x428a2f98L, 0x71374491L, 0xb5c0fbcfL, 0xe9b5dba5L, 0x3956c25bL, 0x59f111f1L,
    0x923f82a4L, 0xab1c5ed5L, 0xd807aa98L, 0x12835b01L, 0x243185beL, 0x550c7dc3L,
    0x72be5d74L, 0x80deb1feL, 0x9bdc06a7L, 0xc19bf174L, 0xe49b69c1L, 0xefbe4786L,
    0x0fc19dc6L, 0x240ca1ccL, 0x2de92c6fL, 0x4a7484aaL, 0x5cb0a9dcL, 0x76f988daL,
    0x983e5152L, 0xa831c66dL, 0xb00327c8L, 0xbf597fc7L, 0xc6e00bf3L, 0xd5a79147L,
    0x06ca6351L, 0x14292967L, 0x27b70a85L, 0x2e1b2138L, 0x4d2c6dfcL, 0x53380d13L,
    0x650a7354L, 0x766a0abbL, 0x81c2c92eL, 0x92722c85L, 0xa2bfe8a1L, 0xa81a664bL,
    0xc24b8b70L, 0xc76c51a3L, 0xd192e819L, 0xd6990624L, 0xf40e3585L, 0x106aa070L,
    0x19a4c116L, 0x1e376c08L, 0x2748774cL, 0x34b0bcb5L, 0x391c0cb3L, 0x4ed8aa4aL,
    0x5b9cca4fL, 0x682e6ff3L, 0x748f82eeL, 0x78a5636fL, 0x84c87814L, 0x8cc70208L,
    0x90befffaL, 0xa4506cebL, 0xbef9a3f7L, 0xc67178f2L,
  ]
  let k = raw.map(v => v.to_uint())
  let padded : Array[Byte] = []
  let length = data.length()
  for i in 0..<length {
    padded.push(data[i])
  }
  padded.push(128L.to_byte())
  let rem = padded.length() % 64
  let zeros = if rem <= 56 { 56 - rem } else { 120 - rem }
  for _ in 0..<zeros {
    padded.push(0L.to_byte())
  }
  let bits = length.to_int64() * 8L
  for i in 0..<8 {
    padded.push(((bits >> (56 - i * 8)) & 0xFFL).to_byte())
  }
  let initial : Array[Int64] = [
    0x6a09e667L, 0xbb67ae85L, 0x3c6ef372L, 0xa54ff53aL, 0x510e527fL, 0x9b05688cL,
    0x1f83d9abL, 0x5be0cd19L,
  ]
  let h = initial.map(v => v.to_uint())
  let total = padded.length() / 64
  for block in 0..<total {
    let w : Array[UInt] = Array::make(64, 0L.to_uint())
    for i in 0..<16 {
      w[i] = sha256_word_be(padded, block * 64 + i * 4)
    }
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
      let t1 = hh + s1 + ch + k[i] + w[i]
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
  let out : Array[Byte] = []
  let mask = 0xFFL.to_uint()
  for value in h {
    for i in 0..<4 {
      let shift = 24 - i * 8
      out.push(((value >> shift) & mask).to_byte())
    }
  }
  Bytes::from_array(out[:])
}

///|
/// Lowercase hexadecimal SHA-256 digest of `data`.
pub fn sha256_hex(data : BytesView) -> String {
  @hex.encode(sha256_digest(data)[:])
}
