///| RFC 8785 / JCS and fixed-seed canonicalization property tests.
///|
///| Sources for the first six vectors (pinned commit
///| 32a48195b9b20fe67b1795e39e4509f14d860b45):
///| https://github.com/cyberphone/json-canonicalization/tree/master/testdata
///| The number vectors come from RFC 8785 Appendix B, Table 1.

///|
fn parse_ok(text : String) -> Json raise {
  match parse_json_text_strict(text) {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      Json::null()
    }
  }
}

///|
fn check_jcs_vector(label : String, input : String, expected : String) -> Unit raise {
  assert_true(!label.is_empty())
  let parsed = parse_ok(input)
  let canonical = match canonicalize_jcs(parsed) {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      ""
    }
  }
  assert_true(canonical == expected)
  let reparsed = parse_ok(canonical)
  let twice = match canonicalize_jcs(reparsed) {
    Ok(value) => value
    Err(_) => {
      assert_true(false)
      ""
    }
  }
  assert_true(twice == canonical)
}

///|
priv struct NfcMapNormalizer {
  marker : Int
}

///|
impl NormalizerPort for NfcMapNormalizer with fn normalize(self : NfcMapNormalizer, value : String) -> Result[String, ErrorCode] {
  ignore(self.marker)
  Ok(value.replace_all(old="e\u{0301}", new="\u{00e9}"))
}

///|
test "JCS sourced vectors (25) and idempotence" {
  let vectors : Array[(String, String, String)] = [
    ("cyberphone/arrays.json", "[\n  56,\n  {\n    \"d\": true,\n    \"10\": null,\n    \"1\": [ ]\n  }\n]\n", "[56,{\"1\":[],\"10\":null,\"d\":true}]"),
    ("cyberphone/french.json", "{\n  \"peach\": \"This sorting order\",\n  \"péché\": \"is wrong according to French\",\n  \"pêche\": \"but canonicalization MUST\",\n  \"sin\":   \"ignore locale\"\n}\n", "{\"peach\":\"This sorting order\",\"péché\":\"is wrong according to French\",\"pêche\":\"but canonicalization MUST\",\"sin\":\"ignore locale\"}"),
    ("cyberphone/structures.json", "{\n  \"1\": {\"f\": {\"f\": \"hi\",\"F\": 5} ,\"\\n\": 56.0},\n  \"10\": { },\n  \"\": \"empty\",\n  \"a\": { },\n  \"111\": [ {\"e\": \"yes\",\"E\": \"no\" } ],\n  \"A\": { }\n}", "{\"\":\"empty\",\"1\":{\"\\n\":56,\"f\":{\"F\":5,\"f\":\"hi\"}},\"10\":{},\"111\":[{\"E\":\"no\",\"e\":\"yes\"}],\"A\":{},\"a\":{}}"),
    ("cyberphone/unicode.json", "{\n  \"Unnormalized Unicode\":\"A\\u030a\"\n}\n", "{\"Unnormalized Unicode\":\"Å\"}"),
    ("cyberphone/values.json", "{\n  \"numbers\": [333333333.33333329, 1E30, 4.50, 2e-3, 0.000000000000000000000000001],\n  \"string\": \"\\u20ac$\\u000F\\u000aA'\\u0042\\u0022\\u005c\\\\\\\"\\/\",\n  \"literals\": [null, true, false]\n}", "{\"literals\":[null,true,false],\"numbers\":[333333333.3333333,1e+30,4.5,0.002,1e-27],\"string\":\"€$\\u000f\\nA'B\\\"\\\\\\\\\\\"/\"}"),
    ("cyberphone/weird.json", "{\n  \"\\u20ac\": \"Euro Sign\",\n  \"\\r\": \"Carriage Return\",\n  \"\\u000a\": \"Newline\",\n  \"1\": \"One\",\n  \"\\u0080\": \"Control\\u007f\",\n  \"\\ud83d\\ude02\": \"Smiley\",\n  \"\\u00f6\": \"Latin Small Letter O With Diaeresis\",\n  \"\\ufb33\": \"Hebrew Letter Dalet With Dagesh\",\n  \"</script>\": \"Browser Challenge\"\n}\n", "{\"\\n\":\"Newline\",\"\\r\":\"Carriage Return\",\"1\":\"One\",\"</script>\":\"Browser Challenge\",\"\":\"Control\u{7f}\",\"ö\":\"Latin Small Letter O With Diaeresis\",\"€\":\"Euro Sign\",\"😂\":\"Smiley\",\"דּ\":\"Hebrew Letter Dalet With Dagesh\"}"),
    ("RFC8785-B/zero", "{\"n\":0}", "{\"n\":0}"),
    ("RFC8785-B/minus zero", "{\"n\":-0}", "{\"n\":0}"),
    ("RFC8785-B/min pos", "{\"n\":5e-324}", "{\"n\":5e-324}"),
    ("RFC8785-B/min neg", "{\"n\":-5e-324}", "{\"n\":-5e-324}"),
    ("RFC8785-B/max pos", "{\"n\":1.7976931348623157e+308}", "{\"n\":1.7976931348623157e+308}"),
    ("RFC8785-B/max neg", "{\"n\":-1.7976931348623157e+308}", "{\"n\":-1.7976931348623157e+308}"),
    ("RFC8785-B/max pos int", "{\"n\":9007199254740992}", "{\"n\":9007199254740992}"),
    ("RFC8785-B/max neg int", "{\"n\":-9007199254740992}", "{\"n\":-9007199254740992}"),
    ("RFC8785-B/near 2^68", "{\"n\":295147905179352830000}", "{\"n\":295147905179352830000}"),
    ("RFC8785-B/large 1", "{\"n\":9.999999999999997e+22}", "{\"n\":9.999999999999997e+22}"),
    ("RFC8785-B/large 2", "{\"n\":1e+23}", "{\"n\":1e+23}"),
    ("RFC8785-B/large 3", "{\"n\":1.0000000000000001e+23}", "{\"n\":1.0000000000000001e+23}"),
    ("RFC8785-B/e21 boundary below", "{\"n\":999999999999999900000}", "{\"n\":999999999999999900000}"),
    ("RFC8785-B/e21 boundary", "{\"n\":1e+21}", "{\"n\":1e+21}"),
    ("RFC8785-B/e-6 boundary below", "{\"n\":9.999999999999997e-7}", "{\"n\":9.999999999999997e-7}"),
    ("RFC8785-B/e-6 boundary", "{\"n\":0.000001}", "{\"n\":0.000001}"),
    ("RFC8785-B/333 decimal", "{\"n\":333333333.33333325}", "{\"n\":333333333.33333325}"),
    ("RFC8785-B/small neg", "{\"n\":-0.0000033333333333333333}", "{\"n\":-0.0000033333333333333333}"),
    ("RFC8785-B/round even", "{\"n\":1424953923781206.2}", "{\"n\":1424953923781206.2}"),
  ]
  for vector in vectors {
    let (label, input, expected) = vector
    check_jcs_vector(label, input, expected)
  }
}

///|
test "JCS fixed-seed 200 property cases: order invariance, hash, idempotence" {
  let rng = DeterministicRng::new(0xC0FFEEUL)
  let numbers : Array[Double] = [0.0, -0.0, 1.0, -42.0, 4.5, 0.002, 1.0e21, 333333333.3333333]
  let texts : Array[String] = ["", "alpha", "quote\"slash\\", "line\nfeed", "tab\tend", "~tilde"]
  for i in 0..<200 {
    let n1 = numbers[(Rng::next_u64(rng) % 8UL).to_int()]
    let n2 = numbers[(Rng::next_u64(rng) % 8UL).to_int()]
    let s1 = texts[(Rng::next_u64(rng) % 6UL).to_int()]
    let s2 = texts[(Rng::next_u64(rng) % 6UL).to_int()]
    let flag = (Rng::next_u64(rng) % 2UL) == 0UL
    let arr = Json::array([Json::number(n1), Json::string(s1), Json::boolean(flag)])
    let inner_a : Map[String, Json] = Map([])
    inner_a["z"] = Json::number(n2)
    inner_a["a"] = Json::string(s2)
    let inner_b : Map[String, Json] = Map([])
    inner_b["a"] = Json::string(s2)
    inner_b["z"] = Json::number(n2)
    let map_a : Map[String, Json] = Map([])
    map_a["m"] = Json::number(i.to_double())
    map_a["a"] = Json::string(s1)
    map_a["arr"] = arr
    map_a["nested"] = Json::object(inner_a)
    map_a["bool"] = Json::boolean(flag)
    map_a["nil"] = Json::null()
    let map_b : Map[String, Json] = Map([])
    map_b["nil"] = Json::null()
    map_b["nested"] = Json::object(inner_b)
    map_b["bool"] = Json::boolean(flag)
    map_b["arr"] = Json::array([
      Json::number(n1),
      Json::string(s1),
      Json::boolean(flag),
    ])
    map_b["a"] = Json::string(s1)
    map_b["m"] = Json::number(i.to_double())
    let ja = Json::object(map_a)
    let jb = Json::object(map_b)
    let ca = match canonicalize_jcs(ja) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    let cb = match canonicalize_jcs(jb) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    assert_true(ca == cb)
    let roundtrip = parse_ok(ca)
    let again = match canonicalize_jcs(roundtrip) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    assert_true(again == ca)
    let ha = match canonical_params_hash(AsciiNfcNormalizer::new(), Fnv1a64Hasher::new(), ja) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    let hb = match canonical_params_hash(AsciiNfcNormalizer::new(), Fnv1a64Hasher::new(), jb) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    assert_true(ha == hb)
  }
}

///|
test "JCS rejects non-finite numbers and NFC port converges composed/decomposed" {
  let nan : Double = 0x7FF8000000000000L.reinterpret_as_double()
  let infinity : Double = 0x7FF0000000000000L.reinterpret_as_double()
  let limit_result = validate_json_limits(Json::number(nan))
  assert_true(match limit_result {
    Err(SCHEMA_INVALID) => true
    _ => false
  })
  let nonfinite_result = canonicalize_jcs(Json::number(infinity))
  assert_true(match nonfinite_result {
    Err(SCHEMA_INVALID) => true
    _ => false
  })
  let composed = parse_ok("{\"reason\":\"caf\u{00e9}\"}")
  let decomposed = parse_ok("{\"reason\":\"cafe\u{0301}\"}")
  let h1 = canonical_params_hash(NfcMapNormalizer::{ marker: 0 }, Fnv1a64Hasher::new(), composed)
  let h2 = canonical_params_hash(NfcMapNormalizer::{ marker: 0 }, Fnv1a64Hasher::new(), decomposed)
  assert_true(h1 == h2)
  let ascii_reject = canonical_params_hash(AsciiNfcNormalizer::new(), Fnv1a64Hasher::new(), composed)
  assert_true(match ascii_reject {
    Err(SCHEMA_INVALID) => true
    _ => false
  })
}

///|
test "JCS bytes API matches canonical string encoding and rejects non-finite" {
  let samples : Array[Json] = [
    Json::object({
      "z": Json::string("plain ascii"),
      "a": Json::string("line\nfeed\ttab"),
      "q": Json::string("quote\"slash\\"),
      "ctl": Json::string("\u{0001}\u{001f}\u{007f}"),
      "cn": Json::string("中文 € 😂"),
      "nested": Json::array([Json::number(4.5), Json::boolean(true), Json::null()]),
    }),
    Json::object({
      "peach": Json::string("This sorting order"),
      "péché": Json::string("is wrong according to French"),
      "pêche": Json::string("canonicalization MUST"),
      "sin": Json::string("ignore locale"),
    }),
  ]
  for sample in samples {
    let text = match canonicalize_jcs(sample) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        ""
      }
    }
    let bytes = match canonicalize_jcs_bytes(sample) {
      Ok(value) => value
      Err(_) => {
        assert_true(false)
        b""
      }
    }
    assert_true(bytes == @utf8.encode(text))
  }
  let nan : Double = 0x7FF8000000000000L.reinterpret_as_double()
  assert_true(match canonicalize_jcs_bytes(Json::number(nan)) {
    Err(SCHEMA_INVALID) => true
    _ => false
  })
}