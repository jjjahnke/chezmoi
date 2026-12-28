#!/bin/bash
# Put the keys of a working kubeconfig into Vault, where its chezmoi template reads them.
# Nothing is written to disk and no key is printed or put on a command line: the keys go
# from the file to Vault through a pipe.
#
#   kubeconfig-keys-to-vault.sh [FILE] [VAULT_PATH]
#   defaults: ~/.kube/configs/gpu-server.yaml   secret/kube/personal/gpu-server
#
# Use it when `chezmoi apply` says the kubeconfig "has changed since chezmoi last wrote it"
# and the file on disk is the one that works. Vault keeps the old version (KV version 2).
set -euo pipefail
FILE="${1:-$HOME/.kube/configs/gpu-server.yaml}"
WHERE="${2:-secret/kube/personal/gpu-server}"
[ -f "$FILE" ] || { echo "no such file: $FILE" >&2; exit 1; }
[ "$(yq e '.clusters | length' "$FILE")" = 1 ] && [ "$(yq e '.users | length' "$FILE")" = 1 ] \
  || { echo "expected one cluster and one user in $FILE" >&2; exit 1; }
for k in '.clusters[0].cluster."certificate-authority-data"' '.users[0].user."client-certificate-data"' '.users[0].user."client-key-data"'; do
  [ "$(yq e "$k | length > 100" "$FILE")" = true ] || { echo "missing in $FILE: $k" >&2; exit 1; }
done
kubectl --kubeconfig "$FILE" get --raw /version >/dev/null \
  || { echo "this kubeconfig does not reach the cluster; nothing stored" >&2; exit 1; }
yq -o=json e '{"ca_crt": .clusters[0].cluster."certificate-authority-data",
               "client_crt": .users[0].user."client-certificate-data",
               "client_key": .users[0].user."client-key-data"}' "$FILE" \
  | vault kv put "$WHERE" - >/dev/null
echo "stored the keys of $FILE at $WHERE"
echo "check: chezmoi diff ~/.kube/configs/gpu-server.yaml   (should show no key changes)"
