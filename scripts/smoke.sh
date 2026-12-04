#!/usr/bin/env bash
# Post-deploy smoke test: probe every Caddy route over HTTPS from the LAN.
# Usage: bash scripts/smoke.sh [subdomain ...]   (DOMAIN defaults to lab.craigrose.au)
#   RETRIES (default 6) x RETRY_DELAY seconds (default 20) per route, to allow Komodo time to redeploy.
#   With subdomain args, only those routes are probed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOMAIN="${DOMAIN:-lab.craigrose.au}"
RETRIES="${RETRIES:-6}"
RETRY_DELAY="${RETRY_DELAY:-20}"

if [ "$#" -gt 0 ]; then
  SUBS="$*"
else
  SUBS="$(grep -oE 'host [a-z0-9-]+\.\{\$DOMAIN\}' "$ROOT/caddy/Caddyfile" | awk '{print $2}' | cut -d. -f1 | sort -u)"
fi

FAILS=0
probe() {  # prints "<http_code> <curl_exit>"
  local code rc
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "https://$1/" 2>/dev/null)"; rc=$?
  echo "${code:-000} $rc"
}

for sub in $SUBS; do
  host="$sub.$DOMAIN"
  i=1
  while :; do
    read -r code rc <<<"$(probe "$host")"
    if [ "$rc" = 0 ] && [ "$code" -lt 500 ]; then
      printf '  \033[32mPASS\033[0m %-35s HTTP %s\n' "$host" "$code"; break
    fi
    if [ "$i" -ge "$RETRIES" ]; then
      printf '  \033[31mFAIL\033[0m %-35s HTTP %s (curl exit %s) after %s tries\n' "$host" "$code" "$rc" "$i"
      FAILS=$((FAILS + 1)); break
    fi
    i=$((i + 1)); sleep "$RETRY_DELAY"
  done
done

# Unmatched hosts must be aborted (no response), not served.
bogus="smoke-$RANDOM.$DOMAIN"
read -r code rc <<<"$(probe "$bogus")"
if [ "$rc" = 6 ]; then
  printf '  \033[33mSKIP\033[0m %-35s does not resolve (no wildcard DNS); abort fallback not checked\n' "$bogus"
elif [ "$rc" != 0 ] || [ "$code" = 000 ]; then
  printf '  \033[32mPASS\033[0m %-35s aborted as expected\n' "$bogus"
else
  printf '  \033[31mFAIL\033[0m %-35s returned HTTP %s; expected abort\n' "$bogus" "$code"
  FAILS=$((FAILS + 1))
fi

echo
if [ "$FAILS" -gt 0 ]; then echo "RESULT: FAIL ($FAILS)"; exit 1; fi
echo "RESULT: PASS"
