///|
/// Regression coverage for the consolidated `/api/v1/me` read: one SQL
/// statement replaces the display name, department, settings, provider
/// probe/lookup and setup-state round trips, while the response contract and
/// model configuration projection stay identical.
fn me_test_actor(subject : String, scopes : Array[String]) -> Json {
  let scopeList : Json = Json::array(scopes.map(scope => Json::string(scope)))
  {
    "id": "11111111-1111-1111-1111-111111111111",
    "subject": subject,
    "client": "console",
    "department": "sales-east",
    "person_scopes": scopeList,
    "agent_scopes": scopeList,
    "client_scopes": scopeList,
    "denied": [],
  }
}

///|
fn me_test_provider_row(status : String, providerType : String) -> Json {
  {
    "id": "provider-1",
    "name": "测试供应商",
    "provider_type": providerType,
    "base_url": "https://models.example.test/v1",
    "default_model": "model-a",
    "allowed_models": ["model-a"],
    "available_models": ["model-a"],
    "api_key_encrypted": "ciphertext",
    "status": status,
    "is_default": true,
    "health_status": "ready",
    "health_error": "",
    "health_at": "",
    "updated": "2026-12-29T00:00:00+08:00",
  }
}

///|
fn me_test_sql_balanced(sql : String) -> Bool {
  let mut depth = 0
  for c in sql {
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth < 0 {
        return false
      }
    }
  }
  depth == 0
}

///|
test "me bundle and model provider reads are single SQL statements" {
  let sql = me_bundle_sql()
  assert_true(sql.has_prefix("select jsonb_build_object("))
  assert_false(sql.contains(";"))
  for key in [
    "'displayName'", "'departments'", "'settings'", "'setupCompleted'", "'modelProvider'",
  ] {
    assert_true(sql.contains(key))
  }
  for table in [
    "from bridge.personnel p",
    "from bridge.bindings b",
    "bridge.org_assignments oa",
    "bridge.org_roles r",
    "from bridge.settings x",
    "from bridge.setup_state s",
    "from bridge.model_providers p",
  ] {
    assert_eq(sql.split(table).collect().length(), 2)
  }
  assert_true(
    sql.contains(
      "order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1",
    ),
  )
  assert_true(sql.contains("for share"))
  assert_true(me_test_sql_balanced(sql))

  let current = model_provider_current_row_sql()
  assert_true(current.has_prefix("select to_jsonb(p) from bridge.model_providers p"))
  assert_false(current.contains(";"))
  assert_eq(current.split("from bridge.model_providers p").collect().length(), 2)
  assert_true(
    current.contains(
      "order by (p.status='active') desc,p.is_default desc,p.created,p.id limit 1",
    ),
  )

  let list = model_provider_list_sql()
  assert_true(list.has_prefix("select jsonb_build_object("))
  assert_false(list.contains(";"))
  assert_true(list.contains("'current'"))
  assert_true(list.contains("'providers'"))
  assert_eq(list.split("from bridge.model_providers p").collect().length(), 3)
  assert_true(
    list.contains("order by p.is_default desc,p.created,p.id"),
  )
  assert_true(me_test_sql_balanced(list))
}

///|
test "model config row projection keeps management and usability gates" {
  let row = me_test_provider_row("active", "openai-compatible")
  let full = me_test_actor("alice", ["catalog", "model"])
  let view = model_config_from_row(full, row, false)
  assert_eq(s(view, "source"), "database")
  assert_true(flag(view, "enabled"))
  assert_true(flag(view, "canManage"))
  assert_true(flag(view, "usable"))
  assert_true(flag(view, "apiKeyConfigured"))
  assert_eq(s(view, "baseUrl"), "")
  assert_eq(s(view, "providerType"), "openai-compatible")
  assert_eq(s(view, "defaultModel"), "model-a")
  assert_eq(s(view, "status"), "active")
  let managed = model_config_from_row(full, row, true)
  assert_eq(s(managed, "baseUrl"), "https://models.example.test/v1")

  // Missing either permission keeps its own flag, but usability requires the
  // model scope and management requires the catalog scope.
  let noModel = me_test_actor("bob", ["catalog"])
  let unmodel = model_config_from_row(noModel, row, false)
  assert_true(flag(unmodel, "canManage"))
  assert_false(flag(unmodel, "usable"))
  let noCatalog = me_test_actor("carol", ["model"])
  let unmanage = model_config_from_row(noCatalog, row, false)
  assert_false(flag(unmanage, "canManage"))
  assert_true(flag(unmanage, "usable"))

  let unsupported = model_config_from_row(
    full,
    me_test_provider_row("active", "legacy-soap"),
    false,
  )
  assert_true(flag(unsupported, "enabled"))
  assert_false(flag(unsupported, "usable"))
  let disabled = model_config_from_row(
    full,
    me_test_provider_row("disabled", "openai-compatible"),
    false,
  )
  assert_false(flag(disabled, "enabled"))
  assert_false(flag(disabled, "usable"))
  assert_eq(s(disabled, "status"), "disabled")
}

///|
test "model config environment fallback stays source and permission accurate" {
  let keys = [
    "MB_MODE",
    "MB_MODEL_ENABLED",
    "MB_MODEL_URL",
    "MB_MODEL_NAME",
    "MB_MODEL_TOKEN",
    "MB_MODEL_TOKEN_FILE",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")
  let full = me_test_actor("alice", ["catalog", "model"])
  let empty = model_config_from_row(full, @json.null, false)
  assert_eq(s(empty, "source"), "none")
  assert_eq(s(empty, "providerType"), "openai-compatible")
  assert_false(flag(empty, "enabled"))
  assert_false(flag(empty, "usable"))
  assert_true(flag(empty, "canManage"))
  assert_eq(s(empty, "baseUrl"), "")

  @env.set_env_var("MB_MODEL_ENABLED", "true")
  @env.set_env_var("MB_MODEL_URL", "http://127.0.0.1:11434/v1")
  @env.set_env_var("MB_MODEL_NAME", "llama3.2")
  let localView = model_config_from_row(full, @json.null, false)
  assert_eq(s(localView, "source"), "environment")
  assert_eq(s(localView, "providerType"), "ollama")
  assert_eq(s(localView, "status"), "active")
  assert_true(flag(localView, "enabled"))
  assert_true(flag(localView, "usable"))
  assert_eq(s(localView, "baseUrl"), "")
  let managed = model_config_from_row(full, @json.null, true)
  assert_eq(s(managed, "baseUrl"), "http://127.0.0.1:11434/v1")

  @env.set_env_var("MB_MODEL_URL", "https://models.example.test/v1")
  @env.set_env_var("MB_MODEL_TOKEN", "0123456789abcdefghijklmnop")
  let remote = model_config_from_row(full, @json.null, false)
  assert_eq(s(remote, "providerType"), "openai-compatible")
  assert_true(flag(remote, "apiKeyConfigured"))
  let noModel = me_test_actor("bob", ["catalog"])
  assert_false(flag(model_config_from_row(noModel, @json.null, false), "usable"))

  @env.set_env_var("MB_MODEL_ENABLED", "false")
  let off = model_config_from_row(full, @json.null, false)
  assert_eq(s(off, "status"), "disabled")
  assert_false(flag(off, "usable"))
}

///|
test "me view preserves fields, rights, controls and setup state" {
  let keys = [
    "MB_MODE",
    "MB_MODEL_ENABLED",
    "MB_MODEL_URL",
    "MB_MODEL_NAME",
    "MB_MODEL_TOKEN",
    "MB_MODEL_TOKEN_FILE",
    "MB_WRITE_CONTRACT",
  ]
  let saved = vault_test_save(keys)
  defer vault_test_restore(saved)
  for key in keys {
    @env.unset_env_var(key)
  }
  @env.set_env_var("MB_MODE", "test")
  @env.set_env_var("MB_MODEL_ENABLED", "false")
  let departments : Json = [
    { "id": "sales-east", "name": "sales-east", "role": "企业业务员" },
  ]
  let bundle : Json = {
    "displayName": "张三",
    "departments": departments,
    "settings": {
      "writes": true,
      "stop_new_tasks": false,
      "stop_new_dryrun": true,
      "capability_write_kills": ["sales.order"],
      "revision": 7,
    },
    "setupCompleted": false,
    "modelProvider": @json.null,
  }
  let capabilities : Json = [{ "code": "sales.customer_month" }]
  let actor = me_test_actor("alice", ["audit", "catalog", "model"])
  let view = me_view(actor, bundle, capabilities)
  assert_eq(s(view, "name"), "alice")
  assert_eq(s(view, "displayName"), "张三")
  assert_eq(s(view, "client"), "console")
  assert_eq(s(view, "department"), "sales-east")
  assert_eq(get(view, "departments"), departments)
  assert_eq(strings(get(view, "rights")), ["audit", "catalog"])
  assert_eq(get(view, "capabilities"), capabilities)
  let model = get(view, "model")
  assert_eq(s(model, "source"), "none")
  assert_true(flag(model, "canManage"))
  assert_false(flag(view, "writes"))
  let controls = get(view, "controls")
  assert_true(flag(controls, "writes"))
  assert_false(flag(controls, "stopNewTasks"))
  assert_true(flag(controls, "stopNewDryrun"))
  assert_eq(strings(get(controls, "capabilityWriteKills")), ["sales.order"])
  assert_eq(n(controls, "revision"), 7)
  assert_true(flag(view, "setupRequired"))

  // Verified write contract flips the exposed switch without another query.
  @env.set_env_var("MB_WRITE_CONTRACT", "verified")
  assert_true(flag(me_view(actor, bundle, capabilities), "writes"))

  // Non-catalog callers never see setup guidance or management permission.
  let limited = me_test_actor("bob", ["audit", "model"])
  let limitedView = me_view(limited, bundle, capabilities)
  assert_eq(strings(get(limitedView, "rights")), ["audit"])
  assert_false(flag(limitedView, "setupRequired"))
  assert_false(flag(get(limitedView, "model"), "canManage"))

  // Completed setup clears setupRequired only for catalog callers.
  let completed = join(bundle, { "setupCompleted": true })
  assert_false(flag(me_view(actor, completed, capabilities), "setupRequired"))

  // Invalid write contract still fails closed on the /me path.
  @env.set_env_var("MB_WRITE_CONTRACT", "invalid")
  assert_eq(
    vault_test_error(() => ignore(me_view(actor, bundle, capabilities))),
    "WRITE_CONTRACT_INVALID",
  )
}
