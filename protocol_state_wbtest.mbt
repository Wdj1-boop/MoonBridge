///| Protocol, error contract, RFC 3339 and 15-state machine behavior tests.

///|
test "13 frozen error codes and unified response retry semantics" {
  let expected = [
    "OK",
    "AUTHZ_DENIED",
    "SCHEMA_INVALID",
    "QUOTA_EXCEEDED",
    "PRECONDITION_FAILED",
    "APPROVAL_REQUIRED",
    "APPROVAL_MISMATCH",
    "IDEMPOTENCY_CONFLICT",
    "OPERATION_PENDING",
    "OPERATION_UNKNOWN",
    "COMPENSATION_FAILED",
    "AUDIT_UNAVAILABLE",
    "UPSTREAM_ERROR",
  ]
  let codes = all_error_codes()
  assert_true(codes.length() == 13)
  for i in 0..<13 {
    let code = codes[i]
    assert_true(code.wire_name() == expected[i])
    assert_true(match ErrorCode::from_wire_name(expected[i]) {
      Some(found) => found == code
      None => false
    })
    assert_true(!code.sanitized_message().is_empty())
  }
  assert_true(ErrorCode::from_wire_name("NOT_A_CODE") is None)
  assert_true(QUOTA_EXCEEDED.default_retryable())
  assert_true(UPSTREAM_ERROR.default_retryable())
  assert_true(!OPERATION_UNKNOWN.default_retryable())
  let explicit = ApiError::with_explicit_retryable(
    OPERATION_UNKNOWN,
    "outcome unknown",
    false,
    UNKNOWN,
    retry_after=3,
  )
  assert_true(!sdk_should_retry(explicit))
  let err_json = explicit.to_json()
  match err_json {
    Json::Object(map) => {
      assert_true(map.get("code") == Some(Json::string("OPERATION_UNKNOWN")))
      assert_true(map.get("retryable") == Some(Json::boolean(false)))
      assert_true(map.get("operationStatus") == Some(Json::string("UNKNOWN")))
      assert_true(map.get("retryAfter") == Some(Json::number(3.0)))
    }
    _ => assert_true(false)
  }
  let response = ApiResponse::failure_from_error(
    "req-1",
    "trace-1",
    explicit,
    operation_id="op-1",
    audit_id="au-1",
  )
  assert_true(!response.ok)
  assert_true(!response.idempotent_replay)
  let response_json = response.to_json()
  match response_json {
    Json::Object(map) => {
      assert_true(map.contains("protocolVersion"))
      assert_true(map.contains("requestId"))
      assert_true(map.contains("operationId"))
      assert_true(map.contains("ok"))
      assert_true(map.contains("data"))
      assert_true(map.contains("error"))
      assert_true(map.contains("auditId"))
      assert_true(map.contains("traceId"))
      assert_true(map.get("data") == Some(Json::null()))
      assert_true(map.get("operationId") == Some(Json::string("op-1")))
      assert_true(map.get("auditId") == Some(Json::string("au-1")))
    }
    _ => assert_true(false)
  }
  let ok = ApiResponse::ok(
    "req-2",
    "trace-2",
    Json::object(Map([])),
    operation_id="op-2",
    idempotent_replay=true,
  )
  assert_true(ok.ok)
  assert_true(ok.idempotent_replay)
  assert_true(ok.to_json().stringify().contains("\"idempotentReplay\":true"))
}

///|
test "strict protocol rejects duplicate keys, bad encoding, nonfinite and limits" {
  expect_result_error(parse_json_text_strict("{\"a\":1,\"a\":2}"), SCHEMA_INVALID)
  expect_result_error(parse_json_text_strict("NaN"), SCHEMA_INVALID)
  let invalid_utf8 = Bytes::from_array([b'\xff', b'\xfe'])
  expect_result_error(parse_json_bytes_strict(invalid_utf8), SCHEMA_INVALID)
  let inf : Double = 0x7FF0000000000000L.reinterpret_as_double()
  expect_result_error(validate_json_limits(Json::number(inf)), SCHEMA_INVALID)
  let huge_string = Json::string("x".repeat(8193))
  expect_result_error(validate_json_limits(huge_string), SCHEMA_INVALID)
  let huge_array : Array[Json] = []
  for _ in 0..<257 {
    huge_array.push(Json::null())
  }
  expect_result_error(validate_json_limits(Json::array(huge_array)), SCHEMA_INVALID)
  let huge_object : Map[String, Json] = Map([])
  for i in 0..<65 {
    huge_object["k" + i.to_string()] = Json::null()
  }
  expect_result_error(validate_json_limits(Json::object(huge_object)), SCHEMA_INVALID)
  let deep_text = "[".repeat(20) + "0" + "]".repeat(20)
  expect_result_error(parse_json_text_strict(deep_text), SCHEMA_INVALID)
  let long_text = "{\"a\":\"" + "x".repeat(70000) + "\"}"
  expect_result_error(parse_json_text_strict(long_text), SCHEMA_INVALID)
  let envelope_map : Map[String, Json] = Map([])
  envelope_map["protocolVersion"] = Json::string("1.0")
  envelope_map["requestId"] = Json::string("req-1")
  envelope_map["capability"] = Json::string("order.refund.create")
  envelope_map["contractVersion"] = Json::string("1.4.0")
  envelope_map["mode"] = Json::string("dryrun")
  envelope_map["idempotencyKey"] = Json::string("idem-0001")
  envelope_map["deadline"] = Json::string("2026-12-16T09:10:00+08:00")
  envelope_map["params"] = refund_params(100L)
  envelope_map["traceparent"] = Json::string("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
  envelope_map["context"] = Json::object(Map([]))
  expect_result_error(parse_envelope(Json::object(envelope_map)), SCHEMA_INVALID)
  envelope_map.remove("context")
  envelope_map["traceparent"] = Json::string("00-00000000000000000000000000000000-00f067aa0ba902b7-01")
  expect_result_error(parse_envelope(Json::object(envelope_map)), SCHEMA_INVALID)
  envelope_map["traceparent"] = Json::string("ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
  expect_result_error(parse_envelope(Json::object(envelope_map)), SCHEMA_INVALID)
}

///|
test "strict envelope parses valid dryrun/commit and rejects commit field misuse" {
  let base : Map[String, Json] = Map([])
  base["protocolVersion"] = Json::string("1.0")
  base["requestId"] = Json::string("req-commit-1")
  base["capability"] = Json::string("order.refund.create")
  base["contractVersion"] = Json::string("1.4.0")
  base["mode"] = Json::string("commit")
  base["idempotencyKey"] = Json::string("idem-0001")
  base["deadline"] = Json::string("2026-12-16T09:10:00+08:00")
  base["params"] = refund_params(100L)
  base["traceparent"] = Json::string("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
  base["dryRunId"] = Json::string("dr_op_1")
  base["expectedVersion"] = Json::number(7.0)
  base["paramsHash"] = Json::string("p0-fnv1a64:0123456789abcdef")
  base["approvalId"] = Json::string("ap_1")
  let parsed = ok_value(parse_envelope(Json::object(base)))
  assert_true(parsed.mode == Commit)
  assert_true(parsed.dry_run_id == Some("dr_op_1"))
  assert_true(parsed.expected_version == Some(7L))
  assert_true(parsed.approval_id == Some("ap_1"))
  let misuse : Map[String, Json] = Map([])
  for key, value in base {
    misuse[key] = value
  }
  misuse["mode"] = Json::string("dryrun")
  expect_result_error(parse_envelope(Json::object(misuse)), SCHEMA_INVALID)
  let missing_commit : Map[String, Json] = Map([])
  for key, value in base {
    if key != "dryRunId" {
      missing_commit[key] = value
    }
  }
  expect_result_error(parse_envelope(Json::object(missing_commit)), SCHEMA_INVALID)
  let missing_required : Map[String, Json] = Map([])
  for key, value in base {
    if key != "traceparent" {
      missing_required[key] = value
    }
  }
  expect_result_error(parse_envelope(Json::object(missing_required)), SCHEMA_INVALID)
}

///|
test "RFC 3339 parsing handles offsets, fractions and rejects invalid forms" {
  assert_true(ok_value(parse_rfc3339_ms("2026-12-16T09:00:00+08:00")) == now_ms())
  assert_true(ok_value(parse_rfc3339_ms("2026-12-16T01:00:00Z")) == now_ms())
  assert_true(ok_value(parse_rfc3339_ms("2026-12-16T01:00:00z")) == now_ms())
  assert_true(ok_value(parse_rfc3339_ms("2026-12-16T09:00:00.123+08:00")) == now_ms() + 123L)
  assert_true(ok_value(parse_rfc3339_ms("2026-12-16T09:00:00.123456+08:00")) == now_ms() + 123L)
  expect_result_error(parse_rfc3339_ms("2026-12-16T09:00:00"), SCHEMA_INVALID)
  expect_result_error(parse_rfc3339_ms("2026-12-16T09:00:60+08:00"), SCHEMA_INVALID)
  expect_result_error(parse_rfc3339_ms("2026-02-30T09:00:00+08:00"), SCHEMA_INVALID)
  expect_result_error(parse_rfc3339_ms("2026-12-16 09:00:00+08:00"), SCHEMA_INVALID)
}

///|
test "15-state frozen table, terminal semantics and cancel resume guard" {
  let expected = [
    "INIT",
    "PREPARING",
    "PREPARED",
    "APPROVAL_PENDING",
    "APPROVED",
    "COMMITTING",
    "SUCCEEDED",
    "FAILED",
    "COMPENSATING",
    "COMPENSATED",
    "COMPENSATION_FAILED",
    "CANCEL_REQUESTED",
    "CANCELLED",
    "UNKNOWN",
    "MANUAL_REVIEW",
  ]
  let states = all_operation_states()
  assert_true(states.length() == 15)
  let mut terminal_count = 0
  let mut exceptional_count = 0
  for i in 0..<15 {
    let state = states[i]
    assert_true(state.wire_name() == expected[i])
    assert_true(match OperationState::from_wire_name(expected[i]) {
      Some(found) => found == state
      None => false
    })
    if state.is_terminal() {
      terminal_count = terminal_count + 1
    }
    if state.is_exceptional_nonterminal() {
      exceptional_count = exceptional_count + 1
    }
  }
  assert_true(terminal_count == 5)
  assert_true(exceptional_count == 2)
  assert_true(!MANUAL_REVIEW.is_terminal())
  assert_true(!UNKNOWN.is_terminal())
  assert_true(OperationState::COMPENSATION_FAILED.is_terminal())
  assert_true(legal_transition_count() == 31)
  assert_true(UNKNOWN.is_exceptional_nonterminal())
  assert_true(!UNKNOWN.can_transition_to(COMPENSATING))
  assert_true(!SUCCEEDED.can_transition_to(COMPENSATING))
  assert_true(MANUAL_REVIEW.can_transition_to(SUCCEEDED))
  assert_true(MANUAL_REVIEW.can_transition_to(FAILED))
  assert_true(ok_value(transition_operation(UNKNOWN, FAILED, None)) == FAILED)
  expect_result_error(transition_operation(UNKNOWN, COMMITTING, None), PRECONDITION_FAILED)
  assert_true(ok_value(transition_operation(CANCEL_REQUESTED, CANCELLED, Some(APPROVED))) == CANCELLED)
  assert_true(ok_value(transition_operation(CANCEL_REQUESTED, COMMITTING, Some(COMMITTING))) == COMMITTING)
  assert_true(ok_value(transition_operation(CANCEL_REQUESTED, UNKNOWN, Some(UNKNOWN))) == UNKNOWN)
  expect_result_error(
    transition_operation(CANCEL_REQUESTED, CANCELLED, Some(COMMITTING)),
    PRECONDITION_FAILED,
  )
  expect_result_error(transition_operation(CANCEL_REQUESTED, CANCELLED, None), PRECONDITION_FAILED)
  expect_result_error(transition_operation(APPROVED, SUCCEEDED, None), PRECONDITION_FAILED)
}
