///| Short-lived, audience- and scope-bound opaque delegation tokens.
///| Raw tokens are returned once; PostgreSQL stores only SHA-256 hashes.

///|
fn issue_delegation(a : Json, audience : String, scopes : Array[String], capabilityAgentId~ : String = "", capabilityInterfaceId~ : String = "") -> Json raise {
  check(audience.length() > 0 && audience.length() <= 190, 422, "DELEGATION_AUDIENCE_INVALID")
  check(!scopes.is_empty() && scopes.length() <= 12, 422, "DELEGATION_SCOPE_REQUIRED")
  for scope in scopes {
    check(scope.length() <= 190, 422, "DELEGATION_SCOPE_DENIED")
    if capabilityAgentId.is_empty() {
      check(allowed(a, scope), 403, "DELEGATION_SCOPE_DENIED")
    } else {
      check(agent_execution_allowed(a, capabilityAgentId, capabilityInterfaceId), 403, "DELEGATION_SCOPE_DENIED")
    }
  }
  let jti = uuid()
  let raw = "mbd_" + uuid().replace_all(old="-", new="") + uuid().replace_all(old="-", new="")
  let inserted = db((
    #|insert into bridge.delegation_tokens(jti,token_hash,binding,department,subject,client,agent,audience,scopes,epoch,expires,capability_agent_id,capability_interface_id)
    #|select $1::jsonb->>'jti',sha256(convert_to($1::jsonb->>'raw','UTF8')),b.id,b.department,b.subject,b.client,b.agent,$1::jsonb->>'audience',array(select jsonb_array_elements_text($1::jsonb->'scopes')),b.epoch,least(now()+interval '60 seconds',b.valid_until),$1::jsonb->>'capabilityAgentId',$1::jsonb->>'capabilityInterfaceId'
    #|from bridge.bindings b where b.id=($1::jsonb->>'binding')::uuid and b.active and b.valid_until>now() and b.epoch=($1::jsonb->>'epoch')::int
    #|returning jsonb_build_object('jti',jti,'expires',expires,'expiresIn',greatest(0,floor(extract(epoch from expires-now()))::int))
  ), args={ "jti": jti, "raw": raw, "binding": s(a, "id"), "epoch": n(a, "epoch"), "audience": audience, "scopes": Json::array(scopes.map(scope => @json.to_json(scope))), "capabilityAgentId": capabilityAgentId, "capabilityInterfaceId": capabilityInterfaceId })
  check(inserted != @json.null, 403, "DELEGATION_CHANGED")
  event(s(a, "subject"), jti, "delegation.issued", details={ "audience": audience, "scopes": Json::array(scopes.map(scope => @json.to_json(scope))) })
  { "accessToken": raw, "tokenType": "Bearer", "expiresIn": n(inserted, "expiresIn"), "expires": s(inserted, "expires"), "jti": jti, "audience": audience, "scopes": Json::array(scopes.map(scope => @json.to_json(scope))) }
}

///|
fn exchange_delegation(a : Json, input : Json) -> Json raise {
  exact(input, ["audience", "scopes"])
  issue_delegation(a, required(input, "audience", limit=190), strings(get(input, "scopes")))
}

///|
/// Delegated tokens are downstream audience credentials, not interactive
/// subject credentials. Keeping them out of token exchange prevents unbounded
/// audience hopping and makes the no-redelegation boundary explicit.
fn delegation_exchange_subject_allowed(authorization : String) -> Bool {
  !authorization.has_prefix("Bearer mbd_")
}

///|
fn exchange_delegation_request(req : @http.RequestHeader, input : Json) -> Json raise {
  check(
    delegation_exchange_subject_allowed(header(req, "Authorization")),
    403,
    "DELEGATION_CHAIN_DENIED",
  )
  let a = transaction(() => authenticate(req))
  if s(input, "grant_type").is_empty() { return exchange_delegation(a, input) }
  exact(input, ["grant_type", "subject_token", "subject_token_type", "requested_token_type", "audience", "scope"])
  check(s(input, "grant_type") == "urn:ietf:params:oauth:grant-type:token-exchange", 400, "UNSUPPORTED_GRANT_TYPE")
  check(s(input, "subject_token_type") == "urn:ietf:params:oauth:token-type:access_token" && s(input, "requested_token_type") == "urn:ietf:params:oauth:token-type:access_token", 400, "UNSUPPORTED_TOKEN_TYPE")
  let authorization = header(req, "Authorization")
  check(authorization.has_prefix("Bearer ") && authorization[7:].to_owned() == required(input, "subject_token", limit=8192), 403, "SUBJECT_TOKEN_MISMATCH")
  let scopes = s(input, "scope").split(" ").to_array().map(scope => scope.to_owned()).filter(scope => !scope.is_empty())
  let issued = issue_delegation(a, required(input, "audience", limit=190), scopes)
  join(issued, { "access_token": s(issued, "accessToken"), "issued_token_type": "urn:ietf:params:oauth:token-type:access_token", "token_type": "Bearer", "expires_in": n(issued, "expiresIn"), "scope": scopes.join(" ") })
}

///|
fn parse_form_body(raw : String) -> Json raise {
  check(raw.length() <= 16384, 413, "BODY_LIMIT")
  let values : Map[String, Json] = Map([])
  for pair in raw.split("&").to_array() {
    let parts = pair.split("=").to_array()
    check(parts.length() == 2, 400, "INVALID_FORM")
    let key = @percent.decode(parts[0].replace_all(old="+", new=" "))
    let value = @percent.decode(parts[1].replace_all(old="+", new=" "))
    check(!values.contains(key), 400, "FORM_DUPLICATE_KEY")
    values[key] = @json.to_json(value)
  }
  Json::object(values)
}

///|
fn revoke_delegation(a : Json, input : Json) -> Json raise {
  exact(input, ["jti"])
  console_only(a)
  let revoked = db("update bridge.delegation_tokens set revoked=true where jti=$1::jsonb->>'jti' and binding=($1::jsonb->>'binding')::uuid and not revoked returning jsonb_build_object('jti',jti,'revoked',true)", args={ "jti": required(input, "jti"), "binding": s(a, "id") })
  check(revoked != @json.null, 404, "DELEGATION_NOT_FOUND")
  event(s(a, "subject"), s(revoked, "jti"), "delegation.revoked")
  revoked
}

///|
fn introspect_delegation(raw : String, audience : String) -> Json raise {
  check(raw.has_prefix("mbd_") && raw.length() == 68 && audience.length() <= 190, 401, "DELEGATION_FORMAT_INVALID")
  let row = db((
    #|select to_jsonb(d) from bridge.delegation_tokens d join bridge.bindings b on b.id=d.binding
    #|where d.token_hash=sha256(convert_to($1::jsonb->>'raw','UTF8')) and not d.revoked and d.expires>now()
    #|and d.audience=$1::jsonb->>'audience' and b.active and b.valid_until>now() and b.epoch=d.epoch
  ), args={ "raw": raw, "audience": audience })
  check(row != @json.null, 401, "DELEGATION_NOT_FOUND")
  let a = actor("id", s(row, "binding"))
  let capabilityAgentId = s(row, "capability_agent_id")
  for scope in strings(get(row, "scopes")) {
    if capabilityAgentId.is_empty() {
      check(allowed(a, scope), 403, "DELEGATION_SCOPE_DENIED")
    } else {
      check(agent_execution_allowed(a, capabilityAgentId, s(row, "capability_interface_id")), 403, "DELEGATION_SCOPE_DENIED")
    }
  }
  ignore(db("update bridge.delegation_tokens set last_used=now() where jti=$1::jsonb->>'jti'", args={ "jti": s(row, "jti") }))
  { "active": true, "jti": s(row, "jti"), "sub": s(row, "subject"), "client_id": s(row, "client"), "agent_id": s(row, "agent"), "department": s(row, "department"), "aud": s(row, "audience"), "scope": strings(get(row, "scopes")).join(" "), "exp": s(row, "expires"), "binding": s(row, "binding"), "epoch": n(row, "epoch") }
}

///|
fn introspect_delegation_service(req : @http.RequestHeader, input : Json) -> Json raise {
  exact(input, ["token", "audience"])
  let serviceId = header(req, "X-MoonBridge-Service-Id")
  let credential = header(req, "X-MoonBridge-Service-Secret")
  check(serviceId.length() <= 190 && credential.length() >= 24 && credential.length() <= 4096, 401, "SERVICE_AUTHENTICATION_REQUIRED")
  let service = db("select to_jsonb(s) from bridge.service_catalog s where id=$1::jsonb->>'id' and status='active' and credential_encrypted is not null and public.pgp_sym_decrypt(credential_encrypted,$1::jsonb->>'key')=$1::jsonb->>'credential'", args={ "id": serviceId, "credential": credential, "key": model_config_key() })
  check(service != @json.null, 401, "SERVICE_AUTHENTICATION_FAILED")
  let audience = required(input, "audience", limit=190)
  check(serviceId == audience, 403, "DELEGATION_AUDIENCE_DENIED")
  introspect_delegation(required(input, "token", limit=512), audience)
}
