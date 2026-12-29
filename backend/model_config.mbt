///|
fn supported_model_provider(provider : String) -> Bool {
  ["openai-compatible", "ollama"].contains(provider)
}

///|
fn model_config_key() -> String raise {
  let key = env_secret("MB_MODEL_CONFIG_KEY", "MODEL_CONFIG_KEY_REQUIRED")
  check(credential_key_valid(key), 503, "MODEL_CONFIG_KEY_REQUIRED")
  key
}

///|
/// Parses the environment model fallback switch. Unset or `false` disables the
/// fallback; any other value than `true`/`false` fails closed instead of being
/// silently treated as disabled.
fn model_env_flag() -> Bool raise {
  match env("MB_MODEL_ENABLED").trim() {
    "" | "false" => false
    "true" => true
    _ => raise Reject(503, "MODEL_CONFIGURATION")
  }
}

///|
fn model_env_token_valid(token : String) -> Bool {
  token.length() <= 4096 &&
  token.iter().all(c => {
    let code = c.to_int()
    code > 32 && code < 127
  })
}

///|
/// Validates the environment-variable model fallback at API and Worker
/// startup. When enabled, the URL must pass the same outbound policy as the
/// runtime call path, the default model must be present and bounded, and a
/// remote OpenAI-compatible endpoint requires a 24-4096 character printable
/// ASCII bearer token (loopback Ollama may omit it). The token source is
/// resolved even while disabled because `/api/v1/me` reads it regardless of the
/// switch, so a conflicting `MB_MODEL_TOKEN`/`_FILE` or unreadable secret file
/// must stop startup instead of failing every session request.
fn model_env_validate() -> Unit raise {
  let enabled = model_env_flag()
  let token = env_secret("MB_MODEL_TOKEN", "MODEL_CONFIGURATION", fallback="")
  if !enabled {
    return
  }
  let url = env("MB_MODEL_URL")
  let provider = if local_model_url(url) { "ollama" } else { "openai-compatible" }
  let name = env("MB_MODEL_NAME")
  check(
    !url.trim().is_empty() &&
    url.length() <= 1000 &&
    valid_model_url(url, provider) &&
    !name.trim().is_empty() &&
    name.length() <= 190 &&
    control_free(name) &&
    model_env_token_valid(token) &&
    (provider == "ollama" || token.length() >= 24),
    503,
    "MODEL_CONFIGURATION",
  )
}

///|
fn valid_model_url(url : String, provider : String) -> Bool {
  if !supported_model_provider(provider) {
    return false
  }
  if url.contains("@") || url.contains("#") || url.contains("?") {
    return false
  }
  match parse_url_target(url) {
    Some(target) =>
      if provider == "ollama" {
        target.scheme == "http" && local_model_url(url)
      } else if target.scheme == "https" {
        model_url_https_public(url)
      } else {
        env("MB_MODE") == "test" && local_model_url(url)
      }
    None => false
  }
}

///|
fn model_endpoint(config : Json) -> String {
  let raw = s(config, "baseUrl")
  let base = if raw.has_suffix("/") { raw[:raw.length() - 1].to_owned() } else { raw }
  if base.has_suffix("/chat/completions") {
    base
  } else if base.has_suffix("/v1") {
    base + "/chat/completions"
  } else {
    base + "/v1/chat/completions"
  }
}

///|
fn public_model_provider(row : Json, manage : Bool) -> Json {
  {
    "id": s(row, "id"),
    "name": s(row, "name"),
    "providerType": s(row, "provider_type"),
    "baseUrl": if manage { s(row, "base_url") } else { "" },
    "defaultModel": s(row, "default_model"),
    "allowedModels": get(row, "allowed_models"),
    "availableModels": get(row, "available_models"),
    "apiKeyConfigured": get(row, "api_key_encrypted") != @json.null,
    "enabled": s(row, "status") == "active",
    "status": s(row, "status"),
    "isDefault": flag(row, "is_default"),
    "healthStatus": s(row, "health_status"),
    "healthError": s(row, "health_error"),
    "healthAt": s(row, "health_at"),
    "updatedAt": s(row, "updated"),
  }
}

///|
fn model_providers_configured() -> Bool raise {
  db("select to_jsonb(exists(select 1 from bridge.model_providers))") == Json::boolean(true)
}

///|
/// Selects the current model provider in one ordered query: active providers
/// first, then default/creation order. A single query replaces the former
/// `exists` probe plus active/fallback lookups.
fn model_provider_current_row_sql() -> String {
  "select to_jsonb(p) from bridge.model_providers p order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1"
}

///|
fn model_current_row() -> Json raise {
  db(model_provider_current_row_sql())
}

///|
/// Builds the public model configuration view from one provider row (or JSON
/// null when no provider exists), falling back to the environment model
/// configuration. Shared by `/me`, `/model-status` and `/model-config`.
fn model_config_from_row(a : Json, row : Json, manage : Bool) -> Json raise {
  if row != @json.null {
    let current = public_model_provider(row, manage)
    return join(current, {
      "source": "database",
      "canManage": allowed(a, "catalog"),
      "usable": flag(current, "enabled") &&
      supported_model_provider(s(current, "providerType")) &&
      allowed(a, "model"),
    })
  }
  let url = env("MB_MODEL_URL")
  let enabled = model_env_flag()
  {
    "id": "provider-default",
    "name": "环境变量模型",
    "enabled": enabled,
    "providerType": if local_model_url(url) { "ollama" } else { "openai-compatible" },
    "baseUrl": if manage { url } else { "" },
    "defaultModel": env("MB_MODEL_NAME"),
    "allowedModels": [],
    "availableModels": [],
    "apiKeyConfigured": !env_secret("MB_MODEL_TOKEN", "MODEL_CONFIGURATION").is_empty(),
    "status": if enabled { "active" } else { "disabled" },
    "isDefault": true,
    "healthStatus": "unknown",
    "healthError": "",
    "healthAt": "",
    "updatedAt": "",
    "source": if url.is_empty() { "none" } else { "environment" },
    "canManage": allowed(a, "catalog"),
    "usable": enabled && allowed(a, "model"),
  }
}

///|
fn model_config_view(a : Json, manage : Bool) -> Json raise {
  console_only(a)
  if manage {
    need(a, "catalog")
  }
  model_config_from_row(a, model_current_row(), manage)
}

///|
/// Single read query for the model provider settings page: current provider
/// selection plus the full provider list replace two to four round trips.
fn model_provider_list_sql() -> String {
  "select jsonb_build_object(" +
  "'current',(select to_jsonb(p) from bridge.model_providers p order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1)," +
  "'providers',coalesce((select jsonb_agg(to_jsonb(p) order by p.is_default desc,p.created,p.id) from bridge.model_providers p),'[]'::jsonb)" +
  ")"
}

///|
fn model_provider_list(a : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  let data = db(model_provider_list_sql())
  join(model_config_from_row(a, get(data, "current"), true), {
    "providers": Json::array(arr(get(data, "providers")).map(row => public_model_provider(row, true))),
  })
}

///|
fn model_runtime_config() -> Json raise {
  if model_providers_configured() {
    let row = db(
      "select jsonb_build_object('id',id,'name',name,'enabled',true,'providerType',provider_type,'baseUrl',base_url,'defaultModel',default_model,'apiKey',case when api_key_encrypted is null then '' else public.pgp_sym_decrypt(api_key_encrypted,$1::jsonb->>'key') end) from bridge.model_providers where status='active' order by is_default desc,created,id limit 1",
      args={ "key": model_config_key() },
    )
    if row != @json.null {
      return row
    }
    return { "enabled": false }
  }
  let url = env("MB_MODEL_URL")
  {
    "id": "provider-default",
    "name": "环境变量模型",
    "enabled": model_env_flag(),
    "providerType": if local_model_url(url) { "ollama" } else { "openai-compatible" },
    "baseUrl": url,
    "defaultModel": env("MB_MODEL_NAME"),
    "apiKey": env_secret("MB_MODEL_TOKEN", "MODEL_CONFIGURATION"),
  }
}

///|
fn model_runtime_config_by_id(id : String) -> Json raise {
  let row = db(
    "select jsonb_build_object('id',id,'name',name,'enabled',status='active','providerType',provider_type,'baseUrl',base_url,'defaultModel',default_model,'apiKey',case when api_key_encrypted is null then '' else public.pgp_sym_decrypt(api_key_encrypted,$1::jsonb->>'key') end) from bridge.model_providers where id=$1::jsonb->>'id'",
    args={ "id": id, "key": model_config_key() },
  )
  check(row != @json.null, 404, "MODEL_PROVIDER_NOT_FOUND")
  row
}

///|
fn save_model_config(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  exact(b, ["id", "name", "enabled", "isDefault", "providerType", "baseUrl", "defaultModel", "allowedModels", "availableModels", "apiKey", "clearApiKey"])
  check(get(b, "enabled") is True || get(b, "enabled") is False, 422, "INVALID_MODEL_CONFIG")
  check(get(b, "isDefault") is True || get(b, "isDefault") is False, 422, "INVALID_MODEL_CONFIG")
  check(get(b, "clearApiKey") is True || get(b, "clearApiKey") is False, 422, "INVALID_MODEL_CONFIG")
  ignore(required(b, "name", limit=100))
  let provider = required(b, "providerType", limit=40)
  check(supported_model_provider(provider), 422, "INVALID_MODEL_PROVIDER")
  let url = required(b, "baseUrl", limit=1000)
  check(valid_model_url(url, provider), 422, "INVALID_MODEL_URL")
  ignore(required(b, "defaultModel", limit=190))
  check(arr(get(b, "allowedModels")).length() <= 100 && arr(get(b, "availableModels")).length() <= 500 && strings(get(b, "allowedModels")).iter().any(item => item.trim().is_empty() || item.length() > 190) == false && strings(get(b, "availableModels")).iter().any(item => item.trim().is_empty() || item.length() > 190) == false, 422, "INVALID_MODEL_LIST")
  let token = s(b, "apiKey")
  check(token.length() <= 4096 && !token.contains("\u0000"), 422, "INVALID_MODEL_TOKEN")
  let id = s(b, "id")
  let existing = if id.is_empty() { @json.null } else { db("select to_jsonb(p) from bridge.model_providers p where id=$1::jsonb->>'id' for update", args={ "id": id }) }
  if !id.is_empty() {
    check(existing != @json.null, 404, "MODEL_PROVIDER_NOT_FOUND")
  }
  let providerId = if id.is_empty() { "provider-" + uuid() } else { id }
  let keep = !flag(b, "clearApiKey") && token.is_empty() && get(existing, "api_key_encrypted") != @json.null
  check(provider == "ollama" || token.length() >= 24 || keep, 422, "MODEL_TOKEN_REQUIRED")
  let configKey = model_config_key()
  if !token.is_empty() {
    check(configKey.length() >= 32, 503, "MODEL_CONFIG_KEY_REQUIRED")
  }
  let makeDefault = flag(b, "isDefault") || !model_providers_configured()
  let args = join(b, {
    "providerId": providerId,
    "actor": s(a, "subject"),
    "key": configKey,
    "status": if flag(b, "enabled") { "active" } else { "disabled" },
    "default": makeDefault,
  })
  if existing != @json.null {
    let connectionChanged = s(existing, "provider_type") != provider ||
      s(existing, "base_url") != url ||
      s(existing, "default_model") != s(b, "defaultModel") ||
      !token.is_empty() ||
      flag(b, "clearApiKey")
    let health = if connectionChanged { "health_status='unknown',health_error=null,health_at=null," } else { "" }
    let encrypted = if flag(b, "clearApiKey") {
      "null"
    } else if token.is_empty() {
      "api_key_encrypted"
    } else {
      "public.pgp_sym_encrypt($1::jsonb->>'apiKey',$1::jsonb->>'key')"
    }
    ignore(db(
      "update bridge.model_providers set name=$1::jsonb->>'name',provider_type=$1::jsonb->>'providerType',base_url=$1::jsonb->>'baseUrl',default_model=$1::jsonb->>'defaultModel',allowed_models=array(select jsonb_array_elements_text($1::jsonb->'allowedModels')),available_models=array(select jsonb_array_elements_text($1::jsonb->'availableModels')),status=$1::jsonb->>'status',api_key_encrypted=" + encrypted + "," + health + "updated=now() where id=$1::jsonb->>'providerId'",
      args~,
    ))
  } else {
    let encrypted = if token.is_empty() { "null" } else { "public.pgp_sym_encrypt($1::jsonb->>'apiKey',$1::jsonb->>'key')" }
    ignore(db(
      "insert into bridge.model_providers(id,name,provider_type,base_url,default_model,allowed_models,available_models,api_key_encrypted,status,is_default) select $1::jsonb->>'providerId',$1::jsonb->>'name',$1::jsonb->>'providerType',$1::jsonb->>'baseUrl',$1::jsonb->>'defaultModel',array(select jsonb_array_elements_text($1::jsonb->'allowedModels')),array(select jsonb_array_elements_text($1::jsonb->'availableModels'))," + encrypted + ",$1::jsonb->>'status',false",
      args~,
    ))
  }
  if makeDefault {
    ignore(db("update bridge.model_providers set is_default=false where id<>$1::jsonb->>'providerId'", args={ "providerId": providerId }))
    ignore(db("update bridge.model_providers set is_default=true where id=$1::jsonb->>'providerId'", args={ "providerId": providerId }))
  }
  event(s(a, "subject"), providerId, "model.provider.save", details={
    "name": s(b, "name"),
    "enabled": flag(b, "enabled"),
    "isDefault": makeDefault,
    "providerType": provider,
    "defaultModel": s(b, "defaultModel"),
    "credentialChanged": !token.is_empty() || flag(b, "clearApiKey"),
  })
  join(model_provider_list(a), { "savedProviderId": providerId })
}

///|
fn default_model_provider(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  exact(b, ["id"])
  let id = required(b, "id")
  let row = db("select to_jsonb(p) from bridge.model_providers p where id=$1::jsonb->>'id' and status='active' for update", args={ "id": id })
  check(row != @json.null, 422, "MODEL_PROVIDER_UNAVAILABLE")
  ignore(db("update bridge.model_providers set is_default=false"))
  ignore(db("update bridge.model_providers set is_default=true,updated=now() where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "model.provider.default")
  model_provider_list(a)
}

///|
fn delete_model_provider(a : Json, b : Json) -> Json raise {
  console_only(a)
  need(a, "catalog")
  exact(b, ["id"])
  let id = required(b, "id")
  let row = db("select to_jsonb(p) from bridge.model_providers p where id=$1::jsonb->>'id' for update", args={ "id": id })
  check(row != @json.null, 404, "MODEL_PROVIDER_NOT_FOUND")
  check(!flag(row, "is_default"), 409, "MODEL_PROVIDER_DEFAULT")
  ignore(db("delete from bridge.model_providers where id=$1::jsonb->>'id'", args={ "id": id }))
  event(s(a, "subject"), id, "model.provider.delete")
  model_provider_list(a)
}

///|
fn model_catalog_url(config : Json) -> String {
  let raw = s(config, "baseUrl")
  let mut base = if raw.has_suffix("/") { raw[:raw.length() - 1].to_owned() } else { raw }
  if base.has_suffix("/chat/completions") {
    base = base[:base.length() - 17].to_owned()
  }
  if s(config, "providerType") == "ollama" {
    if base.has_suffix("/api/tags") {
      base
    } else if base.has_suffix("/v1") {
      base[:base.length() - 3].to_owned() + "/api/tags"
    } else {
      base + "/api/tags"
    }
  } else if base.has_suffix("/models") {
    base
  } else if base.has_suffix("/v1") {
    base + "/models"
  } else {
    base + "/v1/models"
  }
}

///|
async fn model_catalog(config : Json, requireDefault~ : Bool = true) -> Json {
  let provider = s(config, "providerType")
  let model = s(config, "defaultModel")
  if !supported_model_provider(provider) {
    return { "healthy": false, "models": [], "error": "该供应商协议尚未通过执行验收" }
  }
  try {
    let url = model_catalog_url(config)
    if !valid_model_url(url, provider) {
      return { "healthy": false, "models": [], "error": "模型服务地址不符合出站安全策略，请使用公网 HTTPS 地址或本机 Ollama 回环地址" }
    }
    let token = s(config, "apiKey")
    let (response, body) = @async.with_timeout(6000, () => {
      let proxy = outbound_proxy(OutboundModel, url)
      if token.is_empty() {
        @http.get(url, proxy~)
      } else {
        @http.get(url, headers={ "Authorization": "Bearer " + token }, proxy~)
      }
    })
    if response.code == 401 || response.code == 403 {
      return { "healthy": false, "models": [], "error": "模型服务认证失败，请检查 API Key 或访问权限" }
    }
    check(response.code == 200, 502, "MODEL_CATALOG_UNAVAILABLE")
    let payload = body.json()
    let models = if provider == "ollama" {
      arr(get(payload, "models")).map(row => {
        let name = s(row, "name")
        if name.is_empty() { s(row, "model") } else { name }
      }).filter(name => !name.is_empty())
    } else {
      arr(get(payload, "data")).map(row => s(row, "id")).filter(name => !name.is_empty())
    }
    if models.is_empty() {
      return { "healthy": false, "models": [], "error": "模型服务未返回可用模型，请检查服务配置" }
    }
    if requireDefault && !models.contains(model) {
      let hint = if provider == "ollama" { "，请先执行 ollama pull " + model + "，或在供应商配置中修改默认模型" } else { "，请修改默认模型或检查该模型的访问权限" }
      return { "healthy": false, "models": models, "error": "服务中未找到默认模型 " + model + hint }
    }
    { "healthy": true, "models": models, "error": "" }
  } catch {
    _ => {
      let target = if provider == "ollama" { "本地 Ollama" } else { "远程模型服务" }
      { "healthy": false, "models": [], "error": "无法连接" + target + "或模型目录不可用，请确认服务已启动、地址正确且网络可访问" }
    }
  }
}

///|

///|
async fn discover_model_provider(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["id", "providerType", "baseUrl", "apiKey"])
  ignore(transaction(() => {
    let actor = authenticate(req)
    console_only(actor)
    need(actor, "catalog")
    actor
  }))
  let id = s(input, "id")
  let config : Json = if id.is_empty() {
    let provider = required(input, "providerType", limit=40)
    let url = required(input, "baseUrl", limit=1000)
    check(valid_model_url(url, provider), 422, "INVALID_MODEL_URL")
    let token = s(input, "apiKey")
    check(provider == "ollama" || token.length() >= 24, 422, "MODEL_TOKEN_REQUIRED")
    {
      "providerType": provider,
      "baseUrl": url,
      "defaultModel": "",
      "apiKey": token,
    }
  } else {
    model_runtime_config_by_id(id)
  }
  let result = model_catalog(config, requireDefault=false)
  if !id.is_empty() {
    ignore(db(
      "update bridge.model_providers set available_models=array(select jsonb_array_elements_text($1::jsonb->'models')),health_status=$1::jsonb->>'health',health_error=$1::jsonb->>'error',health_at=now(),updated=now() where id=$1::jsonb->>'id'",
      args={ "id": id, "models": get(result, "models"), "health": if flag(result, "healthy") { "ready" } else { "error" }, "error": s(result, "error") },
    ))
  }
  result
}

async fn test_model_provider(req : @http.RequestHeader, input : Json) -> Json {
  exact(input, ["id"])
  let id = required(input, "id")
  ignore(transaction(() => {
    let actor = authenticate(req)
    console_only(actor)
    need(actor, "catalog")
    actor
  }))
  let config = model_runtime_config_by_id(id)
  let result = model_catalog(config)
  let healthy = flag(result, "healthy")
  transaction(() => {
    let fresh = authenticate(req)
    need(fresh, "catalog")
    ignore(db(
      "update bridge.model_providers set available_models=array(select jsonb_array_elements_text($1::jsonb->'models')),health_status=$1::jsonb->>'health',health_error=$1::jsonb->>'error',health_at=now(),updated=now() where id=$1::jsonb->>'id'",
      args={ "id": id, "models": get(result, "models"), "health": if healthy { "ready" } else { "error" }, "error": s(result, "error") },
    ))
    event(s(fresh, "subject"), id, "model.provider.test", details={ "healthy": healthy })
    join(model_provider_list(fresh), { "healthy": healthy, "testedProviderId": id })
  })
}
