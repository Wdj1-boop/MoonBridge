test "HMAC-SHA256 matches RFC 4231 test vectors" {
  // RFC 4231 Test Case 1
  let k1 = Bytes::make(20, 0x0b)
  assert_eq(bytes_hex_lower(hmac_sha256(k1, @utf8.encode("Hi There"))), "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
  // RFC 4231 Test Case 2 (key longer than 64? also test key > block size below)
  assert_eq(bytes_hex_lower(hmac_sha256(@utf8.encode("Jefe"), @utf8.encode("what do ya want for nothing?"))), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
  // RFC 4231 Test Case 6 (key 131 bytes > 64 block size)
  let longKey = Bytes::make(131, 0xaa)
  assert_eq(bytes_hex_lower(hmac_sha256(longKey, @utf8.encode("Test Using Larger Than Block-Size Key - Hash Key First"))), "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
}

test "SigV4 UTC timestamp formatter matches known epochs" {
  assert_eq(minio_amz_time_from_ms(0L), ("19700101T000000Z", "19700101"))
  assert_eq(minio_amz_time_from_ms(1704067200000L), ("20240101T000000Z", "20240101"))
}

test "S3 bucket and object key normalization and validation" {
  assert_eq(s3_normalize_bucket_name("My_Bucket"), "my-bucket")
  assert_true(s3_valid_bucket_name("my-bucket"))
  assert_true(s3_valid_bucket_name(s3_normalize_bucket_name("A")))
  assert_false(s3_valid_bucket_name("Bad_Name"))
  assert_false(s3_valid_bucket_name("ab"))
  assert_eq(minio_s3_canonical_uri("my-bucket", "exports/sales-east/a.csv"), "/my-bucket/exports/sales-east/a.csv")
  assert_eq(minio_s3_canonical_uri("my-bucket", "a b/中"), "/my-bucket/a%20b/%E4%B8%AD")
  let invalidCaught = try { ignore(minio_s3_canonical_uri("my-bucket", "../secret")); true } catch { _ => false }
  assert_false(invalidCaught)
}

test "SigV4 authorization headers are deterministic and structurally complete" {
  let h1 = minio_s3_authorization_headers("AKID", "SECRET", "us-east-1", "PUT", "127.0.0.1:9000", "/my-bucket/a.csv", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "20240101T000000Z", "20240101", "application/octet-stream")
  let h2 = minio_s3_authorization_headers("AKID", "SECRET", "us-east-1", "PUT", "127.0.0.1:9000", "/my-bucket/a.csv", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "20240101T000000Z", "20240101", "application/octet-stream")
  assert_eq(h1["Authorization"], h2["Authorization"])
  assert_true(h1["Authorization"].has_prefix("AWS4-HMAC-SHA256 Credential=AKID/20240101/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature="))
  assert_eq(h1["Authorization"], "AWS4-HMAC-SHA256 Credential=AKID/20240101/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=8aa0799d65ef78637bc6cb8f546d813027b01f17965c552755c915cc7c335bd5")
  assert_eq(h1["x-amz-date"], "20240101T000000Z")
}

test "lowercase hex encoding covers every byte value and empty input" {
  assert_eq(bytes_hex_lower(b""), "")
  assert_eq(bytes_hex_lower(b"\x00\x0f\x10\x7f\x80\xff"), "000f107f80ff")
  let all = Bytes::makei(256, i => (i & 255).to_byte())
  let hex = bytes_hex_lower(all)
  assert_eq(hex.length(), 512)
  assert_eq(hex[:32].to_owned(), "000102030405060708090a0b0c0d0e0f")
  assert_eq(hex[128:160].to_owned(), "404142434445464748494a4b4c4d4e4f")
  assert_eq(hex[480:512].to_owned(), "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
}
