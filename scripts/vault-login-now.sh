# Source this (zsh or bash) when the shell started with a Vault address that no longer answers:
#   source ~/.local/share/chezmoi/scripts/vault-login-now.sh
# It points this shell at Vault by name and logs in the same way ~/.zprofile does.
# login-vault.sh does the same from the chezmoi data but only works when sourced from bash.
export VAULT_ADDR="http://vault.lan:8000"
if [ -f "$HOME/.vault-credentials" ]; then
  . "$HOME/.vault-credentials"
  VAULT_TOKEN=$(vault write -format=json auth/approle/login role_id="$ROLE_ID" secret_id="$SECRET_ID" | jq -r .auth.client_token)
  export VAULT_TOKEN
  unset ROLE_ID SECRET_ID
fi
if [ -n "$VAULT_TOKEN" ] && [ "$VAULT_TOKEN" != null ]; then
  echo "logged in to $VAULT_ADDR"
else
  echo "login to $VAULT_ADDR failed"
fi
