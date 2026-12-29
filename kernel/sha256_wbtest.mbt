///|
test "sha256 matches the FIPS 180-4 test vectors" {
  assert_eq(
    sha256_hex(b""[:]),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    sha256_hex(b"abc"[:]),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    sha256_hex(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"[:]),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
}

///|
test "sha256 digest is 32 bytes and crosses the padding boundary" {
  let digest = sha256_digest(b"abc"[:])
  assert_eq(digest.length(), 32)
  // 56-byte input needs an extra padding block (covered by the FIPS vector);
  // adjacent lengths must still produce distinct 32-byte digests.
  let text = b"abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijklmn"
  let a = sha256_hex(text[:55])
  let b = sha256_hex(text[:56])
  let c = sha256_hex(text[:64])
  assert_eq(a.length(), 64)
  assert_eq(b.length(), 64)
  assert_eq(c.length(), 64)
  assert_true(a != b && b != c && a != c)
}

///|
fn sha256_ref_rotr(x : UInt, n : Int32) -> UInt {
  (x >> n) | (x << (32 - n))
}

///|
/// Independent padded-copy SHA-256 reference used only to cross-check the
/// optimized streaming implementation across padding and block boundaries.
fn sha256_ref_digest(data : BytesView) -> Bytes {
  let k : ReadOnlyArray[UInt] = [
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
  let padded : Array[Byte] = []
  for i in 0..<data.length() {
    padded.push(data[i])
  }
  padded.push(128L.to_byte())
  let rem = padded.length() % 64
  let zeros = if rem <= 56 { 56 - rem } else { 120 - rem }
  for _ in 0..<zeros {
    padded.push(0L.to_byte())
  }
  let bits = data.length().to_int64() * 8L
  for i in 0..<8 {
    padded.push(((bits >> (56 - i * 8)) & 0xFFL).to_byte())
  }
  let h : Array[UInt] = [
    0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU, 0x510e527fU, 0x9b05688cU,
    0x1f83d9abU, 0x5be0cd19U,
  ]
  let total = padded.length() / 64
  for block in 0..<total {
    let w : Array[UInt] = Array::make(64, 0U)
    for i in 0..<16 {
      let mut value = 0U
      for j in 0..<4 {
        let byte = padded[block * 64 + i * 4 + j].to_int() & 0xFF
        value = (value << 8) | byte.reinterpret_as_uint()
      }
      w[i] = value
    }
    for i in 16..<64 {
      let s0 = sha256_ref_rotr(w[i - 15], 7) ^
        sha256_ref_rotr(w[i - 15], 18) ^
        (w[i - 15] >> 3)
      let s1 = sha256_ref_rotr(w[i - 2], 17) ^
        sha256_ref_rotr(w[i - 2], 19) ^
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
      let s1 = sha256_ref_rotr(e, 6) ^ sha256_ref_rotr(e, 11) ^ sha256_ref_rotr(e, 25)
      let ch = (e & f) ^ (e.lnot() & g)
      let t1 = hh + s1 + ch + k[i] + w[i]
      let s0 = sha256_ref_rotr(a, 2) ^ sha256_ref_rotr(a, 13) ^ sha256_ref_rotr(a, 22)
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
  for value in h {
    for i in 0..<4 {
      out.push(((value >> (24 - i * 8)) & 0xFFU).to_byte())
    }
  }
  Bytes::from_array(out[:])
}

///|
test "sha256 streaming digest matches reference across lengths and padding boundaries" {
  let lengths = [
    0, 1, 2, 3, 7, 8, 15, 16, 31, 32, 54, 55, 56, 57, 63, 64, 65, 119, 120,
    121, 127, 128, 129, 191, 192, 193, 255, 256, 257, 1000, 4099,
  ]
  for length in lengths {
    let data = Bytes::makei(length, i => ((i * 37 + (i >> 4) * 11 + 129) & 255).to_byte())
    assert_eq(sha256_digest(data[:]), sha256_ref_digest(data[:]))
  }
  // One million 'a' bytes cross many blocks and are checked against the FIPS
  // 180-4 long-message vector rather than only against the local reference.
  let million = Bytes::make(1000000, 0x61)
  assert_eq(
    sha256_hex(million[:]),
    "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0",
  )
}
