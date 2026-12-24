///|
async fn main {
  if @env.args()[1:] is ["vault-rewrap"] {
    @backend.vault_rewrap_cli()
    return
  }
  if @env.args()[1:] is ["credential-reencrypt"] {
    @backend.credential_reencrypt_cli()
    return
  }
  if @env.args()[1:] is ["credential-reencrypt", "--dry-run"] {
    @backend.credential_reencrypt_cli(dry_run=true)
    return
  }
  @backend.serve()
}
