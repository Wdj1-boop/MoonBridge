///|
async fn main {
  if @env.args()[1:] is ["vault-rewrap"] {
    @backend.vault_rewrap_cli()
    return
  }
  @backend.serve()
}
