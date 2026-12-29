fn remote_config_key(input : Json) -> String {
  s(input, "sourceType") + ":" + (if s(input, "repository").is_empty() { s(input, "host") } else { s(input, "repository") }).to_lower() + ":" + s(input, "rootPath") + ":" + s(input, "repoRef")
}

///|
fn remote_service_key(source : Json) -> String {
  (if s(source, "repository").is_empty() { s(source, "host") } else { s(source, "repository") }).to_lower() + ":" + s(source, "root_path") + ":default"
}

///|
/// Git refs are passed to `git clone --branch=` as one argument; enforce the
/// `git check-ref-format` rules so malformed refs fail with a clear error.
fn remote_ref_valid(value : String) -> Bool {
  if value.is_empty() {
    return true
  }
  if value.length() > 255 || value == "@" {
    return false
  }
  if !control_free(value) ||
    value.contains(" ") ||
    value.contains("..") ||
    value.contains("@{") {
    return false
  }
  if value.has_prefix("-") ||
    value.has_prefix("/") ||
    value.has_suffix("/") ||
    value.has_suffix(".") ||
    value.contains("//") {
    return false
  }
  if value.iter().any(c =>
    c == '~' ||
    c == '^' ||
    c == ':' ||
    c == '?' ||
    c == '*' ||
    c == '[' ||
    c == '\\'
  ) {
    return false
  }
  for part in value.split("/") {
    let component = part.to_owned()
    if component.is_empty() ||
      component.has_prefix(".") ||
      component.has_suffix(".lock") {
      return false
    }
  }
  true
}

///|
fn remote_repository_valid(value : String) -> Bool {
  (value.has_prefix("git@") || value.has_prefix("ssh://")) &&
  value.length() > 4 &&
  control_free(value) &&
  !value.contains(" ")
}

///|
fn remote_host_valid(value : String) -> Bool {
  !value.is_empty() &&
  !value.has_prefix("-") &&
  value.iter().all(c =>
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '.' ||
    c == '_' ||
    c == ':' ||
    c == '-'
  )
}

///|
fn remote_username_valid(value : String) -> Bool {
  let chars = value.to_array()
  if chars.is_empty() || chars.length() > 128 {
    return false
  }
  let first = chars[0]
  let first_ok = (first >= 'a' && first <= 'z') ||
    (first >= 'A' && first <= 'Z') ||
    first == '_'
  if !first_ok {
    return false
  }
  chars.iter().all(c =>
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c == '_' ||
    c == '-'
  )
}

///|
fn remote_root_path_valid(value : String, source_type : String) -> Bool {
  !value.trim().is_empty() &&
  value.length() <= 500 &&
  control_free(value) &&
  !value.contains("..") &&
  (source_type != "sftp" || !value.contains(" "))
}

///|
fn remote_endpoint_valid(value : String) -> Bool {
  control_free(value) &&
  !value.contains(" ") &&
  !value.contains("@") &&
  !value.contains("#") &&
  !value.contains("?") &&
  connector_url_valid(value)
}

///|
fn remote_public_error(reason : String, secret~ : String = "") -> String {
  let redacted = if secret.is_empty() { reason } else { reason.replace_all(old=secret, new="***") }
  let lower = redacted.to_lower()
  if lower.contains("connect ") || lower.contains("ora-") || lower.contains("sp2-") {
    "T100_METADATA_CONNECTION_FAILED"
  } else {
    redacted
  }
}

fn remote_source_public(row : Json) -> Json {
  join(select_fields(row, ["id", "name", "description", "source_type", "host", "port", "username", "repository", "root_path", "repo_ref", "base_url", "service_auth_type", "known_hosts", "include_rules", "exclude_rules", "enabled", "health", "created", "updated"]), {
    "privateKeyConfigured": get(row, "secret_encrypted") != @json.null,
    "health_error": remote_public_error(s(row, "health_error")),
  })
}

///|
fn remote_source_list(a : Json) -> Json raise {
  enterprise_admin(a)
  let rows = arr(db("select coalesce(jsonb_agg(to_jsonb(s) order by updated desc),'[]') from bridge.remote_source_configs s where department=$1::jsonb->>'department'", args={ "department": s(a, "department") }))
  Json::array(rows.map(remote_source_public))
}

///|
fn remote_source_secret(a : Json, id : String) -> Json raise {
  check(valid_uuid(id), 404, "REMOTE_SOURCE_NOT_FOUND")
  let row = db(
    "select to_jsonb(s)||jsonb_build_object('sourceType',source_type,'rootPath',root_path,'repoRef',repo_ref,'baseUrl',base_url,'authType',service_auth_type,'knownHosts',known_hosts,'includeRules',include_rules,'excludeRules',exclude_rules,'privateKey',case when secret_encrypted is null then '' else public.pgp_sym_decrypt(secret_encrypted,$1::jsonb->>'key') end) from bridge.remote_source_configs s where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'",
    args={ "id": id, "department": s(a, "department"), "key": model_config_key() },
  )
  check(row != @json.null, 404, "REMOTE_SOURCE_NOT_FOUND")
  row
}

///|
fn save_remote_source(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  exact(input, ["id", "name", "description", "sourceType", "host", "port", "username", "repository", "rootPath", "repoRef", "baseUrl", "authType", "knownHosts", "privateKey", "includeRules", "excludeRules", "enabled"])
  ignore(required(input, "name", limit=100))
  check(s(input, "description").length() <= 1000, 422, "IMPORT_DESCRIPTION_LIMIT")
  let sourceType = required(input, "sourceType")
  check(["git_ssh", "sftp", "local", "t100_adapter", "t100_metadata", "t100_webservice"].contains(sourceType), 422, "REMOTE_SOURCE_TYPE_INVALID")
  check(sourceType != "local" || env("MB_MODE") == "test", 403, "LOCAL_SOURCE_DISABLED")
  let rootPath = required(input, "rootPath", limit=500)
  check(remote_root_path_valid(rootPath, sourceType), 422, "REMOTE_PATH_INVALID")
  let baseUrl = required(input, "baseUrl", limit=1000)
  check(internal_service_url(baseUrl) && !baseUrl.contains("@") && !baseUrl.contains("#") && !baseUrl.contains("?"), 422, "SERVICE_URL_INVALID")
  check(["none", "bearer"].contains(s(input, "authType")), 422, "SERVICE_AUTH_INVALID")
  check(remote_ref_valid(s(input, "repoRef")), 422, "REMOTE_REF_INVALID")
  check(n(input, "port") >= 1 && n(input, "port") <= 65535, 422, "REMOTE_PORT_INVALID")
  if sourceType == "git_ssh" {
    let repository = required(input, "repository", limit=1000)
    check(remote_repository_valid(repository), 422, "REMOTE_REPOSITORY_INVALID")
  }
  if ["t100_adapter", "t100_webservice"].contains(sourceType) {
    let endpoint = required(input, "repository", limit=1000)
    check(remote_endpoint_valid(endpoint), 422, "T100_ENDPOINT_INVALID")
  }
  if sourceType == "t100_metadata" && !(env("MB_MODE") == "test" && rootPath.has_suffix(".json")) {
    ignore(required(input, "host", limit=255))
    ignore(required(input, "username", limit=128))
    ignore(required(input, "repository", limit=255))
    check(control_free(s(input, "host")) && control_free(s(input, "username")) && control_free(s(input, "repository")) && control_free(s(input, "privateKey")) && control_free(rootPath), 422, "T100_CONNECTION_PARAMETER_INVALID")
    check(!s(input, "host").contains(" ") && !s(input, "username").contains(" ") && !s(input, "repository").contains(" "), 422, "T100_CONNECTION_PARAMETER_INVALID")
  }
  if sourceType == "sftp" {
    ignore(required(input, "host", limit=255))
    ignore(required(input, "username", limit=128))
    check(remote_host_valid(s(input, "host")), 422, "REMOTE_HOST_INVALID")
    check(remote_username_valid(s(input, "username")), 422, "REMOTE_USERNAME_INVALID")
  }
  let mut id = if s(input, "id").is_empty() { uuid() } else { required(input, "id") }
  let mut old = if s(input, "id").is_empty() { @json.null } else { remote_source_secret(a, id) }
  check(old != @json.null || s(input, "id").is_empty(), 404, "REMOTE_SOURCE_NOT_FOUND")
  let privateKey = s(input, "privateKey")
  let knownHosts = s(input, "knownHosts")
  check(privateKey.length() <= 16384 && knownHosts.length() <= 32768, 422, "REMOTE_CREDENTIAL_LIMIT")
  let keep = privateKey.is_empty() && s(old, "privateKey") != ""
  let metadataFile = sourceType == "t100_metadata" && env("MB_MODE") == "test" && rootPath.has_suffix(".json")
  let t100Demo = env("MB_MODE") == "test" && ["t100_adapter", "t100_webservice"].contains(sourceType)
  check(sourceType == "local" || metadataFile || t100Demo || ((!privateKey.is_empty() || keep) && (["t100_adapter", "t100_webservice", "t100_metadata"].contains(sourceType) || !knownHosts.trim().is_empty())), 422, "SSH_PRIVATE_KEY_AND_HOST_REQUIRED")
  check(strings(get(input, "includeRules")).length() <= 20 && strings(get(input, "excludeRules")).length() <= 20, 422, "REMOTE_RULE_LIMIT")
  let duplicate = db("select to_jsonb(id) from bridge.remote_source_configs where department=$1::jsonb->>'department' and config_key=$1::jsonb->>'configKey' and id<>($1::jsonb->>'id')::uuid", args={ "department": s(a, "department"), "configKey": remote_config_key(input), "id": id })
  if old == @json.null && duplicate != @json.null {
    id = str(duplicate)
    old = remote_source_secret(a, id)
  } else {
    check(duplicate == @json.null, 409, "REMOTE_CONFIG_EXISTS")
  }
  let values = join(input, { "id": id, "department": s(a, "department"), "key": model_config_key(), "configKey": remote_config_key(input) })
  if old == @json.null {
    let encrypted = if privateKey.is_empty() { "null" } else { "public.pgp_sym_encrypt($1::jsonb->>'privateKey',$1::jsonb->>'key')" }
    ignore(db(
      "insert into bridge.remote_source_configs(id,department,name,description,source_type,host,port,username,repository,root_path,repo_ref,base_url,service_auth_type,known_hosts,secret_encrypted,include_rules,exclude_rules,enabled,config_key) select ($1::jsonb->>'id')::uuid,$1::jsonb->>'department',$1::jsonb->>'name',$1::jsonb->>'description',$1::jsonb->>'sourceType',$1::jsonb->>'host',($1::jsonb->>'port')::int,$1::jsonb->>'username',$1::jsonb->>'repository',$1::jsonb->>'rootPath',$1::jsonb->>'repoRef',$1::jsonb->>'baseUrl',$1::jsonb->>'authType',$1::jsonb->>'knownHosts'," + encrypted + ",array(select jsonb_array_elements_text($1::jsonb->'includeRules')),array(select jsonb_array_elements_text($1::jsonb->'excludeRules')),($1::jsonb->>'enabled')::boolean,$1::jsonb->>'configKey'",
      args=values,
    ))
  } else {
    let encrypted = if privateKey.is_empty() { "secret_encrypted" } else { "public.pgp_sym_encrypt($1::jsonb->>'privateKey',$1::jsonb->>'key')" }
    ignore(db(
      "update bridge.remote_source_configs set name=$1::jsonb->>'name',description=$1::jsonb->>'description',source_type=$1::jsonb->>'sourceType',host=$1::jsonb->>'host',port=($1::jsonb->>'port')::int,username=$1::jsonb->>'username',repository=$1::jsonb->>'repository',root_path=$1::jsonb->>'rootPath',repo_ref=$1::jsonb->>'repoRef',base_url=$1::jsonb->>'baseUrl',service_auth_type=$1::jsonb->>'authType',known_hosts=$1::jsonb->>'knownHosts',secret_encrypted=" + encrypted + ",include_rules=array(select jsonb_array_elements_text($1::jsonb->'includeRules')),exclude_rules=array(select jsonb_array_elements_text($1::jsonb->'excludeRules')),enabled=($1::jsonb->>'enabled')::boolean,config_key=$1::jsonb->>'configKey',health='unknown',health_error='',updated=now() where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'",
      args=values,
    ))
  }
  event(s(a, "subject"), id, "integration.remote-source.save")
  remote_source_list(a)
}

///|
fn delete_remote_source(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  exact(input, ["id"])
  let id = required(input, "id")
  check(valid_uuid(id), 404, "REMOTE_SOURCE_NOT_FOUND")
  let used = db("select to_jsonb(exists(select 1 from bridge.remote_scan_jobs where source_id=($1::jsonb->>'id')::uuid))", args={ "id": id })
  if used == Json::boolean(true) {
    ignore(db("update bridge.remote_source_configs set enabled=false,updated=now() where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") }))
  } else {
    ignore(db("delete from bridge.remote_source_configs where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") }))
  }
  event(s(a, "subject"), id, "integration.remote-source.delete")
  remote_source_list(a)
}

///|
/// Configuration for the optional remote scanning worker used by both the API
/// (`/api/v1/integration/remote-sources/test`) and the Worker (snapshot jobs).
/// Resolved and validated at process startup so a malformed endpoint or a
/// partial credential fails closed instead of only failing when a scan runs.
priv struct RemoteWorkerEndpoint {
  url : String
  token : String
}

///|
/// The Node remote worker compares the bearer token verbatim, so require
/// printable ASCII without whitespace and a real secret length.
fn remote_worker_token_valid(token : String) -> Bool {
  token.length() >= 32 &&
  token.length() <= 512 &&
  token.iter().all(c => c.to_int() > 32 && c.to_int() < 127)
}

///|
/// Resolve the remote worker endpoint. Both the URL and the token source being
/// absent disables remote scanning (`url` empty; callers still fail with
/// `REMOTE_WORKER_CONFIGURATION`). A token source without an explicit URL keeps
/// the historical loopback default `http://127.0.0.1:3211`. Any other partial
/// or malformed configuration is rejected at startup.
fn remote_worker_endpoint_config() -> RemoteWorkerEndpoint raise {
  let configured_url = env("MB_REMOTE_WORKER_URL").trim().to_owned()
  let direct = env("MB_REMOTE_WORKER_TOKEN")
  let file = env("MB_REMOTE_WORKER_TOKEN_FILE")
  let has_token = !direct.trim().is_empty() || !file.trim().is_empty()
  if configured_url.is_empty() && !has_token {
    return { url: "", token: "" }
  }
  let url = if configured_url.is_empty() {
    "http://127.0.0.1:3211"
  } else {
    configured_url
  }
  let token = env_secret("MB_REMOTE_WORKER_TOKEN", "REMOTE_WORKER_CONFIGURATION")
  check(
    remote_worker_url_valid(url) && remote_worker_token_valid(token),
    503,
    "REMOTE_WORKER_CONFIGURATION",
  )
  { url, token }
}

///|
async fn remote_worker(path : String, input : Json) -> Json {
  let endpoint = remote_worker_endpoint_config()
  check(!endpoint.url.is_empty(), 503, "REMOTE_WORKER_CONFIGURATION")
  let base = endpoint.url
  let token = endpoint.token
  try {
    outbound_guarded("worker", base, async fn() {
      @async.with_timeout(240000, () => {
        let url = base + path
        let proxy = outbound_proxy(OutboundWorker, url)
        let conn = @http.post_stream(url, headers={ "Content-Type": "application/json", "Authorization": "Bearer " + token }, proxy~)
        defer conn.close()
        conn.write(@utf8.encode(input.stringify()))
        let response = conn.end_request()
        let buffer = @buffer.Buffer()
        while conn.read() is Some(chunk) {
          check(buffer.length() + chunk.length() <= 4194304, 502, "REMOTE_WORKER_RESPONSE_LIMIT")
          buffer.write_bytesview(chunk)
        }
        let payload = @json.parse(@utf8.decode(buffer.to_bytes()), reject_duplicate_keys=true)
        if response.code != 200 {
          let reason = s(payload, "error")
          check(false, 422, if reason.is_empty() { "REMOTE_WORKER_FAILED" } else { reason })
        }
        payload
      })
    })
  } catch {
    Reject(code, reason) => raise Reject(code, reason)
    @async.TimeoutError => raise Reject(504, "REMOTE_WORKER_TIMEOUT")
    _ => raise Reject(503, "REMOTE_WORKER_UNAVAILABLE")
  }
}

///|
async fn discover_remote_host_key(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["sourceType", "host", "port", "repository"])
  let a = transaction(() => {
    let actor = authenticate(req)
    enterprise_admin(actor)
    actor
  })
  let sourceType = required(input, "sourceType")
  check(["git_ssh", "sftp"].contains(sourceType), 422, "REMOTE_HOST_KEY_SOURCE_UNSUPPORTED")
  check(n(input, "port") >= 1 && n(input, "port") <= 65535, 422, "REMOTE_PORT_INVALID")
  if sourceType == "sftp" {
    ignore(required(input, "host", limit=255))
    check(remote_host_valid(s(input, "host")), 422, "REMOTE_HOST_INVALID")
  } else {
    ignore(required(input, "repository", limit=1000))
    check(remote_repository_valid(s(input, "repository")), 422, "REMOTE_REPOSITORY_INVALID")
  }
  let result = remote_worker("/host-key", input)
  check(
    s(result, "fingerprint").has_prefix("SHA256:") &&
    s(result, "knownHosts").length() > 0 &&
    s(result, "knownHosts").length() <= 32768 &&
    arr(get(result, "keys")).length() >= 1 &&
    arr(get(result, "keys")).length() <= 6,
    502,
    "REMOTE_HOST_KEY_RESPONSE_INVALID",
  )
  event(s(a, "subject"), "remote-source.host-key", "discover", details={
    "host": s(result, "host"),
    "port": n(result, "port"),
    "keyType": s(result, "keyType"),
  })
  join(result, {
    "trustRequired": true,
    "notice": "请与服务器管理员核对指纹。确认信任后，保存配置即可启用自动主机校验。",
  })
}

///|
async fn test_remote_source(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["id"])
  let a = transaction(() => {
    let actor = authenticate(req)
    enterprise_admin(actor)
    actor
  })
  let id = required(input, "id")
  let source = remote_source_secret(a, id)
  let result = try {
    remote_worker("/test", source)
  } catch {
    Reject(_, reason) => {
      let safeReason = remote_public_error(reason, secret=s(source, "privateKey"))
      ignore(transaction(() => {
        ignore(db("update bridge.remote_source_configs set health='error',health_error=$1::jsonb->>'error',updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": id, "error": safeReason }))
        event(s(a, "subject"), id, "integration.remote-source.test", details={ "healthy": false })
        @json.null
      }))
      return { "healthy": false, "error": safeReason }
    }
    e => raise e
  }
  transaction(() => {
    ignore(db("update bridge.remote_source_configs set health='ready',health_error='',updated=now() where id=($1::jsonb->>'id')::uuid", args={ "id": id }))
    event(s(a, "subject"), id, "integration.remote-source.test", details={ "healthy": true })
    result
  })
}

///|
fn start_remote_scan(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  exact(input, ["sourceId", "repoRef"])
  let sourceId = required(input, "sourceId")
  let source = remote_source_secret(a, sourceId)
  check(flag(source, "enabled"), 409, "REMOTE_SOURCE_DISABLED")
  let serviceKey = remote_service_key(source)
  let active = db("select to_jsonb(j) from bridge.remote_scan_jobs j where department=$1::jsonb->>'department' and service_key=$1::jsonb->>'serviceKey' and status in ('queued','fetching','analyzing') order by created desc limit 1", args={ "department": s(a, "department"), "serviceKey": serviceKey })
  if active != @json.null {
    return { "jobId": s(active, "id"), "runId": s(active, "execution_id"), "status": s(active, "status"), "existing": true }
  }
  let jobId = uuid()
  let repoRef = if s(input, "repoRef").is_empty() { s(source, "repo_ref") } else { s(input, "repoRef") }
  check(remote_ref_valid(repoRef), 422, "REMOTE_REF_INVALID")
  ignore(db(
    "insert into bridge.remote_scan_jobs(id,source_id,binding,department,status,stage,service_key,options) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'source')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'department','queued','等待扫描 Worker',$1::jsonb->>'serviceKey',jsonb_build_object('repoRef',$1::jsonb->>'repoRef')",
    args={ "id": jobId, "source": sourceId, "binding": s(a, "id"), "department": s(a, "department"), "repoRef": repoRef, "serviceKey": serviceKey },
  ))
  ignore(db(
    "insert into bridge.remote_service_results(department,service_key,service_name,source_id,latest_job_id,result_status) values($1::jsonb->>'department',$1::jsonb->>'serviceKey',$1::jsonb->>'name',($1::jsonb->>'source')::uuid,($1::jsonb->>'job')::uuid,'empty') on conflict(department,service_key) do update set latest_job_id=excluded.latest_job_id,source_id=excluded.source_id,service_name=excluded.service_name,updated=now()",
    args={ "department": s(a, "department"), "serviceKey": serviceKey, "name": s(source, "name"), "source": sourceId, "job": jobId },
  ))
  let execution = create_resource(a, definition("remote.scan", department=s(a, "department")), "runs", "QUEUED", jobId, { "input": { "jobId": jobId, "sourceId": sourceId, "repoRef": repoRef } }, scope="catalog")
  ignore(db("update bridge.remote_scan_jobs set execution_id=($1::jsonb->>'execution')::uuid where id=($1::jsonb->>'id')::uuid", args={ "execution": s(execution, "id"), "id": jobId }))
  event(s(a, "subject"), jobId, "integration.remote-scan.queued")
  join(public_resource(execution), { "jobId": jobId, "status": "queued" })
}

///|
fn remote_scan_list(a : Json) -> Json raise {
  enterprise_admin(a)
  db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'sourceId',j.source_id,'sourceName',s.name,'status',j.status,'stage',j.stage,'currentModule',j.current_module,'commitSha',j.commit_sha,'serviceKey',j.service_key,'filesScanned',j.files_scanned,'interfacesFound',j.interfaces_found,'draftImportId',j.draft_import_id,'error',j.error,'created',j.created,'finished',j.finished) order by j.created desc),'[]') from (select * from bridge.remote_scan_jobs where binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' order by created desc limit 30)j join bridge.remote_source_configs s on s.id=j.source_id",
    args={ "binding": s(a, "id"), "department": s(a, "department") },
  )
}

///|
fn remote_scan_view(a : Json, id : String) -> Json raise {
  enterprise_admin(a)
  check(valid_uuid(id), 404, "REMOTE_SCAN_NOT_FOUND")
  let job = db(
    "select to_jsonb(j) from bridge.remote_scan_jobs j where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department'",
    args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") },
  )
  check(job != @json.null, 404, "REMOTE_SCAN_NOT_FOUND")
  let source = remote_source_secret(a, s(job, "source_id"))
  let imported = db("select to_jsonb(i) from bridge.integration_imports i where id=(select draft_import_id from bridge.remote_scan_jobs where id=($1::jsonb->>'id')::uuid)", args={ "id": id })
  let draft = if imported == @json.null { @json.null } else { repair_remote_draft(s(imported, "document"), get(imported, "draft")) }
  join(remote_source_public(source), {
    "job": join(job, { "draft": draft, "importId": s(job, "draft_import_id") }),
  })
}

///|
fn cancel_remote_scan(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  exact(input, ["id"])
  let id = required(input, "id")
  check(valid_uuid(id), 404, "REMOTE_SCAN_NOT_FOUND")
  let result = db(
    "update bridge.remote_scan_jobs set status='cancelled',stage='管理员已取消',finished=now() where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid and department=$1::jsonb->>'department' and status in ('queued','fetching','analyzing') returning jsonb_build_object('id',id,'status',status)",
    args={ "id": id, "binding": s(a, "id"), "department": s(a, "department") },
  )
  check(result != @json.null, 409, "REMOTE_SCAN_STATE_CHANGED")
  event(s(a, "subject"), id, "integration.remote-scan.cancelled")
  result
}

///|
fn remote_job_active(id : String) -> Unit raise {
  let status = str(db("select to_jsonb(status) from bridge.remote_scan_jobs where id=($1::jsonb->>'id')::uuid", args={ "id": id }))
  check(["queued", "fetching", "analyzing"].contains(status), 409, "REMOTE_SCAN_CANCELLED")
}

///|
async fn execute_remote_scan_job(r : Json) -> Json {
  let a = authorized(r)
  let input = get(get(r, "data"), "input")
  let jobId = s(input, "jobId")
  let job = db("select to_jsonb(j) from bridge.remote_scan_jobs j where id=($1::jsonb->>'id')::uuid and binding=($1::jsonb->>'binding')::uuid", args={ "id": jobId, "binding": s(r, "binding") })
  check(job != @json.null, 404, "REMOTE_SCAN_NOT_FOUND")
  errdefer {
    ignore(db("update bridge.remote_scan_jobs set status='failed',stage='远程扫描失败',error='请检查连接、项目内容或默认模型后重试',finished=now() where id=($1::jsonb->>'id')::uuid and status in ('queued','fetching','analyzing')", args={ "id": jobId }) catch { _ => @json.null })
  }
  ignore(db("update bridge.remote_scan_jobs set status='fetching',stage='正在获取只读项目快照',started=coalesce(started,now()) where id=($1::jsonb->>'id')::uuid", args={ "id": jobId }))
  remote_job_active(jobId)
  let source = remote_source_secret(a, s(job, "source_id"))
  let snapshot = remote_worker("/snapshot", join(source, { "repoRef": s(input, "repoRef") }))
  remote_job_active(jobId)
  ignore(db(
    "update bridge.remote_scan_jobs set status='analyzing',stage='正在分析项目接口并生成审核草稿',current_module='静态解析完成，开始语义分析',commit_sha=$1::jsonb->>'commit',snapshot_hash=$1::jsonb->>'snapshot',files_scanned=($1::jsonb->>'files')::int,interfaces_found=($1::jsonb->>'interfaces')::int,evidence=$1::jsonb->'evidence' where id=($1::jsonb->>'id')::uuid",
    args={ "id": jobId, "commit": s(snapshot, "commitSha"), "snapshot": s(snapshot, "snapshotHash"), "files": n(snapshot, "filesScanned"), "interfaces": n(snapshot, "interfacesFound"), "evidence": get(snapshot, "evidence") },
  ))
  let analyzed = analyze_remote_project(a, s(snapshot, "document"))
  remote_job_active(jobId)
  let importId = s(analyzed, "importId")
  let draft = repair_remote_draft(s(snapshot, "document"), get(analyzed, "draft"))
  let revision = if s(snapshot, "commitSha").is_empty() { s(snapshot, "snapshotHash") } else { s(snapshot, "commitSha") }
  let serviceKey = s(job, "service_key")
  ignore(transaction(() => {
    ignore(authorized(r))
    ignore(db(
      "insert into bridge.integration_imports(id,binding,department,file_name,status,document,draft,source_type,source_job_id,source_revision,evidence,service_key) select ($1::jsonb->>'id')::uuid,($1::jsonb->>'binding')::uuid,$1::jsonb->>'department',$1::jsonb->>'fileName','parsed',$1::jsonb->>'document',$1::jsonb->'draft','ssh_scan',($1::jsonb->>'job')::uuid,$1::jsonb->>'revision',$1::jsonb->'evidence',$1::jsonb->>'serviceKey'",
      args={ "id": importId, "binding": s(r, "binding"), "department": s(r, "department"), "fileName": s(source, "name") + ".scan.json", "document": s(snapshot, "document"), "draft": draft, "job": jobId, "revision": revision, "evidence": get(snapshot, "evidence"), "serviceKey": serviceKey },
    ))
    ignore(db("update bridge.remote_scan_jobs set status='review',stage='扫描完成，等待管理员审核',draft_import_id=($1::jsonb->>'import')::uuid,interfaces_found=($1::jsonb->>'count')::int,finished=now() where id=($1::jsonb->>'id')::uuid", args={ "import": importId, "count": arr(get(draft, "interfaces")).length(), "id": jobId }))
    ignore(db(
      "insert into bridge.remote_service_results(department,service_key,service_name,source_id,latest_job_id,current_import_id,result_status,latest_version) values($1::jsonb->>'department',$1::jsonb->>'serviceKey',$1::jsonb->>'name',($1::jsonb->>'source')::uuid,($1::jsonb->>'job')::uuid,($1::jsonb->>'import')::uuid,'review',$1::jsonb->>'revision') on conflict(department,service_key) do update set latest_job_id=excluded.latest_job_id,current_import_id=excluded.current_import_id,result_status=case when remote_service_results.published_import_id is not null and remote_service_results.published_import_id<>excluded.current_import_id then 'updated' else 'review' end,latest_version=excluded.latest_version,service_name=excluded.service_name,updated=now()",
      args={ "department": s(r, "department"), "serviceKey": serviceKey, "name": s(get(draft, "service"), "name"), "source": s(job, "source_id"), "job": jobId, "import": importId, "revision": revision },
    ))
    event("worker", jobId, "integration.remote-scan.review", details={ "importId": importId, "revision": revision })
    @json.null
  }))
  { "status": "COMPLETED", "jobId": jobId, "draftImportId": importId, "interfacesFound": arr(get(draft, "interfaces")).length() }
}


///|
fn remote_result_list(a : Json) -> Json raise {
  enterprise_admin(a)
  db(
    "select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'serviceKey',r.service_key,'serviceName',r.service_name,'resultStatus',r.result_status,'latestVersion',r.latest_version,'updated',r.updated,'sourceId',r.source_id,'sourceName',s.name,'sourceType',s.source_type,'latestJobId',j.id,'latestStatus',j.status,'latestStage',j.stage,'latestError',j.error,'currentImportId',r.current_import_id,'publishedImportId',r.published_import_id,'interfacesFound',j.interfaces_found,'agentCount',case when r.current_import_id is null then 0 else 3 end) order by r.updated desc),'[]') from bridge.remote_service_results r left join bridge.remote_source_configs s on s.id=r.source_id left join bridge.remote_scan_jobs j on j.id=r.latest_job_id where r.department=$1::jsonb->>'department'",
    args={ "department": s(a, "department") },
  )
}

///|
fn remote_result_view(a : Json, id : String) -> Json raise {
  enterprise_admin(a)
  check(valid_uuid(id), 404, "REMOTE_RESULT_NOT_FOUND")
  let result = db("select to_jsonb(r) from bridge.remote_service_results r where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department'", args={ "id": id, "department": s(a, "department") })
  check(result != @json.null, 404, "REMOTE_RESULT_NOT_FOUND")
  let source = db("select to_jsonb(s) from bridge.remote_source_configs s where id=(select source_id from bridge.remote_service_results where id=($1::jsonb->>'id')::uuid)", args={ "id": id })
  let imported = db("select to_jsonb(i) from bridge.integration_imports i where id=(select current_import_id from bridge.remote_service_results where id=($1::jsonb->>'id')::uuid)", args={ "id": id })
  let versions = db("select coalesce(jsonb_agg(jsonb_build_object('id',id,'status',status,'revision',source_revision,'created',created,'applied',applied) order by created desc),'[]') from (select * from bridge.integration_imports where department=$1::jsonb->>'department' and service_key=$1::jsonb->>'serviceKey' order by created desc limit 20)v", args={ "department": s(a, "department"), "serviceKey": s(result, "service_key") })
  let executions = db("select coalesce(jsonb_agg(jsonb_build_object('id',id,'status',status,'stage',stage,'error',error,'created',created,'finished',finished) order by created desc),'[]') from (select * from bridge.remote_scan_jobs where department=$1::jsonb->>'department' and service_key=$1::jsonb->>'serviceKey' order by created desc limit 20)j", args={ "department": s(a, "department"), "serviceKey": s(result, "service_key") })
  join(result, {
    "source": if source == @json.null { @json.null } else { remote_source_public(source) },
    "importId": s(result, "current_import_id"),
    "draft": if imported == @json.null { @json.null } else { repair_remote_draft(s(imported, "document"), get(imported, "draft")) },
    "versions": versions,
    "executions": executions,
  })
}

///|
fn remote_result_status(a : Json, input : Json) -> Json raise {
  enterprise_admin(a)
  exact(input, ["id", "action"])
  let id = required(input, "id")
  let action = required(input, "action")
  check(["disable", "enable"].contains(action), 422, "REMOTE_RESULT_ACTION_INVALID")
  check(valid_uuid(id), 404, "REMOTE_RESULT_NOT_FOUND")
  let result = db("select to_jsonb(r) from bridge.remote_service_results r where id=($1::jsonb->>'id')::uuid and department=$1::jsonb->>'department' for update", args={ "id": id, "department": s(a, "department") })
  check(result != @json.null, 404, "REMOTE_RESULT_NOT_FOUND")
  let status = if action == "disable" { "disabled" } else if get(result, "published_import_id") != @json.null { "published" } else { "review" }
  ignore(db("update bridge.remote_service_results set result_status=$1::jsonb->>'status',updated=now() where id=($1::jsonb->>'id')::uuid", args={ "status": status, "id": id }))
  event(s(a, "subject"), id, "integration.remote-result." + action)
  remote_result_list(a)
}
