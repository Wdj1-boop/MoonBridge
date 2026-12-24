///|
/// Offline re-encryption of database credential ciphertexts from the current
/// credential key to the next one.
///
/// `api credential-reencrypt` (or `--dry-run`) runs as a maintenance command:
/// stop API/Worker first so no process keeps writing with the old key, provide
/// the current key through `MB_MODEL_CONFIG_KEY`/`_FILE` (or Vault Transit)
/// and the target key through `MB_MODEL_CONFIG_KEY_NEXT`/`_FILE`, then rotate.
/// All encrypted tables are locked and updated in one transaction in bounded
/// batches. Any decryption, key or database failure rolls the whole transaction
/// back, leaving every row unchanged.

///|
const CREDENTIAL_REENCRYPT_BATCH : Int32 = 100

///|
fn credential_reencrypt_pair(
  current : String,
  next : String,
) -> (String, String) raise {
  check(credential_key_valid(current), 503, "MODEL_CONFIG_KEY_REQUIRED")
  check(
    credential_key_valid(next),
    503,
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  check(current != next, 503, "CREDENTIAL_ROTATION_CONFIG_INVALID")
  (current, next)
}

///|
async fn credential_reencrypt_keys() -> (String, String) raise {
  let next = env_secret(
    "MB_MODEL_CONFIG_KEY_NEXT",
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  check(
    credential_key_valid(next),
    503,
    "CREDENTIAL_ROTATION_CONFIG_INVALID",
  )
  vault_load_secrets()
  credential_key_load()
  let current = env_secret("MB_MODEL_CONFIG_KEY", "MODEL_CONFIG_KEY_REQUIRED")
  credential_reencrypt_pair(current, next)
}

///|
fn credential_reencrypt_text_sql(table : String, column : String) -> String {
  let sql =
    $|with picked as (
    $|  select id from bridge.\{table}
    $|  where \{column} is not null and id > $1::jsonb->>'after'
    $|  order by id
    $|  limit \{CREDENTIAL_REENCRYPT_BATCH}
    $|), changed as (
    $|  update bridge.\{table} target
    $|  set \{column} = public.pgp_sym_encrypt(
    $|    public.pgp_sym_decrypt(target.\{column}, $1::jsonb->>'from'),
    $|    $1::jsonb->>'to'
    $|  )
    $|  from picked
    $|  where target.id = picked.id
    $|  returning target.id
    $|)
    $|select jsonb_build_object(
    $|  'count', (select count(*) from changed),
    $|  'next', coalesce((select max(id) from changed), '')
    $|)
  sql
}

///|
fn credential_reencrypt_uuid_sql(table : String, column : String) -> String {
  let sql =
    $|with picked as (
    $|  select id from bridge.\{table}
    $|  where \{column} is not null and id > ($1::jsonb->>'after')::uuid
    $|  order by id
    $|  limit \{CREDENTIAL_REENCRYPT_BATCH}
    $|), changed as (
    $|  update bridge.\{table} target
    $|  set \{column} = public.pgp_sym_encrypt(
    $|    public.pgp_sym_decrypt(target.\{column}, $1::jsonb->>'from'),
    $|    $1::jsonb->>'to'
    $|  )
    $|  from picked
    $|  where target.id = picked.id
    $|  returning target.id
    $|)
    $|select jsonb_build_object(
    $|  'count', (select count(*) from changed),
    $|  'next', coalesce((select max(id::text) from changed), '')
    $|)
  sql
}

///|
fn credential_reencrypt_single_sql(table : String, column : String) -> String {
  let sql =
    $|with changed as (
    $|  update bridge.\{table} target
    $|  set \{column} = public.pgp_sym_encrypt(
    $|    public.pgp_sym_decrypt(target.\{column}, $1::jsonb->>'from'),
    $|    $1::jsonb->>'to'
    $|  )
    $|  where target.\{column} is not null
    $|  returning target.id::text
    $|)
    $|select jsonb_build_object(
    $|  'count', (select count(*) from changed),
    $|  'next', ''
    $|)
  sql
}

///|
fn credential_reencrypt_text_table(
  table : String,
  column : String,
  from : String,
  to : String,
) -> Int32 raise {
  let sql = credential_reencrypt_text_sql(table, column)
  let mut after = ""
  let mut total = 0
  for ;; {
    let row = db(sql, args={ "from": from, "to": to, "after": after })
    let count = n(row, "count")
    let next = s(row, "next")
    total += count
    if count == 0 {
      break
    }
    after = next
  }
  total
}

///|
fn credential_reencrypt_uuid_table(
  table : String,
  column : String,
  from : String,
  to : String,
) -> Int32 raise {
  let sql = credential_reencrypt_uuid_sql(table, column)
  let mut after = "00000000-0000-0000-0000-000000000000"
  let mut total = 0
  for ;; {
    let row = db(sql, args={ "from": from, "to": to, "after": after })
    let count = n(row, "count")
    let next = s(row, "next")
    total += count
    if count == 0 {
      break
    }
    after = next
  }
  total
}

///|
fn credential_reencrypt_single_table(
  table : String,
  column : String,
  from : String,
  to : String,
) -> Int32 raise {
  let row = db(
    credential_reencrypt_single_sql(table, column),
    args={ "from": from, "to": to },
  )
  n(row, "count")
}

///|
fn credential_reencrypt_run(
  from : String,
  to : String,
  dry_run~ : Bool = false,
) -> Json raise {
  check(from != to, 503, "CREDENTIAL_ROTATION_CONFIG_INVALID")
  try {
    ignore(db("BEGIN"))
    errdefer ignore(db("ROLLBACK") catch { _ => @json.null })
    // Block concurrent INSERT/UPDATE (but not plain SELECT) for the whole
    // rotation so no old-key row can slip in between batches.
    ignore(db(
      "lock table bridge.model_providers,bridge.model_configs,bridge.middleware_configs,bridge.service_catalog,bridge.remote_source_configs in share row exclusive mode",
    ))
    let providers = credential_reencrypt_text_table(
      "model_providers",
      "api_key_encrypted",
      from,
      to,
    )
    let legacy = credential_reencrypt_single_table(
      "model_configs",
      "api_key_encrypted",
      from,
      to,
    )
    let middleware = credential_reencrypt_text_table(
      "middleware_configs",
      "secret_encrypted",
      from,
      to,
    )
    let services = credential_reencrypt_text_table(
      "service_catalog",
      "credential_encrypted",
      from,
      to,
    )
    let remote = credential_reencrypt_uuid_table(
      "remote_source_configs",
      "secret_encrypted",
      from,
      to,
    )
    let total = providers + legacy + middleware + services + remote
    let summary : Json = {
      "tables": {
        "model_providers": providers,
        "model_configs": legacy,
        "middleware_configs": middleware,
        "service_catalog": services,
        "remote_source_configs": remote,
      },
      "total": total,
    }
    if dry_run {
      ignore(db("ROLLBACK"))
    } else {
      ignore(db("COMMIT"))
    }
    summary
  } catch {
    Reject(_, _) => raise Reject(503, "CREDENTIAL_REENCRYPT_FAILED")
    other => raise other
  }
}

///|
async fn credential_reencrypt_result(dry_run~ : Bool = false) -> Json raise {
  let (from, to) = credential_reencrypt_keys()
  let summary = credential_reencrypt_run(from, to, dry_run~)
  join(summary, { "dryRun": dry_run })
}

///|
/// `api credential-reencrypt [--dry-run]` maintenance entrypoint. Prints one
/// JSON object and exits non-zero on failure. The keys and plaintext
/// credentials are never printed or logged.
pub async fn credential_reencrypt_cli(dry_run~ : Bool = false) -> Unit {
  let output = try {
    let result = credential_reencrypt_result(dry_run~)
    join(result, { "ok": true })
  } catch {
    Reject(_, code) => { "ok": false, "error": code }
    _ => { "ok": false, "error": "INTERNAL" }
  }
  println(output.stringify())
  if !(get(output, "ok") is True) {
    @env.exit(1)
  }
}
