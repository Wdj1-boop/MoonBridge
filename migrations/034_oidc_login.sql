-- Native OIDC Authorization Code + PKCE login state and opaque session store.
-- Only hashes of the browser state and session token are persisted; login
-- transactions are single use and time bounded.
BEGIN;
CREATE TABLE IF NOT EXISTS bridge.oidc_login_states (
  state_hash bytea PRIMARY KEY,
  nonce text NOT NULL,
  code_verifier text NOT NULL,
  redirect_path text NOT NULL,
  created timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  consumed_at timestamptz
);
CREATE INDEX IF NOT EXISTS oidc_login_states_expiry ON bridge.oidc_login_states(expires_at);
CREATE TABLE IF NOT EXISTS bridge.oidc_sessions (
  token_hash bytea PRIMARY KEY,
  subject text NOT NULL,
  created timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS oidc_sessions_expiry ON bridge.oidc_sessions(expires_at);
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.oidc_login_states TO mb_runtime;
GRANT SELECT,INSERT,UPDATE,DELETE ON bridge.oidc_sessions TO mb_runtime;
COMMIT;
