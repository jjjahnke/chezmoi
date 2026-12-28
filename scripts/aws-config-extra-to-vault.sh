#!/bin/bash
# Store the three values of ~/.aws/config that the template keeps out of git (the repo is
# public): the admin login session, the sign-in address and the claude-home account number.
# They go from the file to Vault through a pipe; nothing is printed or written to disk.
# Run once, and again if `aws login` or `aws configure sso` changes one of them.
set -euo pipefail
FILE="${1:-$HOME/.aws/config}"
WHERE="secret/personal/aws/config-extra"
python3 - "$FILE" <<'PY' | vault kv put "$WHERE" - >/dev/null
import configparser, json, sys
c = configparser.ConfigParser()
c.read(sys.argv[1])
out = {
    "admin_login_session": c["profile admin"]["login_session"],
    "sso_start_url": c["sso-session tormenta"]["sso_start_url"],
    "claude_home_account_id": c["profile claude-home"]["sso_account_id"],
}
assert all(out.values())
print(json.dumps(out))
PY
echo "stored 3 values at $WHERE"
echo "check: chezmoi diff ~/.aws/config   (should print nothing)"
