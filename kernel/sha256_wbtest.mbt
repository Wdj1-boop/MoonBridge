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
