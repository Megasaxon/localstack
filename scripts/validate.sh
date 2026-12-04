#!/usr/bin/env bash
# Static validation for the localstack Komodo stacks.
# Usage: bash scripts/validate.sh        (SKIP_CADDY=1 to skip the docker-based Caddyfile check)
# Exit code: 0 = all checks passed (warnings allowed), 1 = at least one failure.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

SUBNET_PREFIX="10.10.10."
RESERVED_IPS="10.10.10.1 10.10.10.8 10.10.10.163"   # router, NAS, immich (external)

FAILS=0
WARNS=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$*"; WARNS=$((WARNS + 1)); }

# Dummy values so compose interpolation succeeds without real secrets.
export CF_API_TOKEN="dummyDummyDummyDummyDummyDummyDummy12345"  # 40 chars: passes the cloudflare module format check
export DOMAIN="example.test" EMAIL="test@example.test" ADMIN_PASSWORD="dummy"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

STACKS=""
for f in */docker-compose.yml; do STACKS="$STACKS ${f%%/*}"; done

# ---------------------------------------------------------------- compose syntax
echo "== Compose syntax"
for s in $STACKS; do
  if out="$(docker compose -f "$s/docker-compose.yml" config --format json 2>&1 >"$TMP/$s.json")"; then
    pass "$s/docker-compose.yml"
    [ -n "$out" ] && printf '%s\n' "$out" | sed 's/^/       /'
  else
    fail "$s/docker-compose.yml"
    printf '%s\n' "$out" | sed 's/^/       /'
    rm -f "$TMP/$s.json"
  fi
done

# ---------------------------------------------------------------- caddyfile
echo "== Caddyfile"
if [ "${SKIP_CADDY:-0}" = "1" ]; then
  warn "Caddyfile validation skipped (SKIP_CADDY=1)"
elif [ ! -f "$TMP/caddy.json" ]; then
  fail "cannot determine caddy image (caddy compose invalid)"
else
  CADDY_IMAGE="$(jq -r '.services.caddy.image' "$TMP/caddy.json")"
  docker image inspect "$CADDY_IMAGE" >/dev/null 2>&1 || docker pull -q "$CADDY_IMAGE" >/dev/null 2>&1
  if out="$(docker run --rm \
      -e DOMAIN -e EMAIL -e CF_API_TOKEN \
      -v "$ROOT/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" \
      "$CADDY_IMAGE" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile 2>&1)"; then
    pass "caddy validate ($CADDY_IMAGE)"
  else
    fail "caddy validate ($CADDY_IMAGE)"
    printf '%s\n' "$out" | grep -v '^{"level":"info"' | tail -n 15 | sed 's/^/       /'
  fi
fi

# ---------------------------------------------------------------- invariants
echo "== Network invariants"
: >"$TMP/ips"
for s in $STACKS; do
  [ -f "$TMP/$s.json" ] || continue
  ext="$(jq -r '.networks.main_vlan.external // false' "$TMP/$s.json")"
  if [ "$ext" = "true" ]; then pass "$s: main_vlan is external"; else fail "$s: main_vlan must be declared external: true"; fi
  jq -r --arg s "$s" '.services | to_entries[]
      | "\($s)/\(.key) \(.value.networks.main_vlan.ipv4_address // "NONE")"' "$TMP/$s.json" >>"$TMP/ips"
done

while read -r svc ip; do
  if [ "$ip" = "NONE" ]; then
    fail "$svc: no static ipv4_address on main_vlan"; continue
  fi
  case "$ip" in
    "$SUBNET_PREFIX"*) ;;
    *) fail "$svc: $ip is outside ${SUBNET_PREFIX}0/24" ;;
  esac
  for r in $RESERVED_IPS; do
    [ "$ip" = "$r" ] && fail "$svc: $ip is reserved (router/NAS/external service)"
  done
done <"$TMP/ips"

dups="$(awk '$2!="NONE"{print $2}' "$TMP/ips" | sort | uniq -d)"
if [ -n "$dups" ]; then
  for d in $dups; do fail "duplicate IP $d used by: $(awk -v ip="$d" '$2==ip{printf "%s ", $1}' "$TMP/ips")"; done
else
  pass "static IPs are unique ($(wc -l <"$TMP/ips" | tr -d ' ') services)"
fi

echo "== Caddy routes"
KNOWN_IPS="$RESERVED_IPS $(awk '{print $2}' "$TMP/ips" | tr '\n' ' ')"
grep -nE '^\s*reverse_proxy' caddy/Caddyfile | while IFS= read -r line; do
  lno="${line%%:*}"
  target="$(printf '%s' "${line#*:}" | awk '{print $2}')"
  ip="$(printf '%s' "$target" | grep -oE '^([0-9]{1,3}\.){3}[0-9]{1,3}' || true)"
  if [ -z "$ip" ]; then
    echo "PASS caddy/Caddyfile:$lno $target (hostname target, not IP-checked)"
  elif printf ' %s ' "$KNOWN_IPS" | grep -q " $ip "; then
    echo "PASS caddy/Caddyfile:$lno $target"
  else
    echo "FAIL caddy/Caddyfile:$lno $target -> $ip is not a known service IP"
  fi
done >"$TMP/routes"
while read -r kind rest; do
  if [ "$kind" = "PASS" ]; then pass "$rest"; else fail "$rest"; fi
done <"$TMP/routes"

echo "== Secrets"
secret_hits="$(grep -nEi '^\s*-?\s*[A-Z_]*(TOKEN|PASSWORD|SECRET|API_KEY|PRIVATE_KEY)[A-Z_]*\s*[:=]\s*[^$[:space:]]' */docker-compose.yml || true)"
if [ -n "$secret_hits" ]; then
  printf '%s\n' "$secret_hits" | while IFS= read -r h; do echo "$h"; done >"$TMP/secrets"
  while IFS= read -r h; do fail "literal secret value: $h"; done <"$TMP/secrets"
else
  pass "no literal secret values in compose files"
fi
tracked_env="$(git ls-files | grep -E '(^|/)\.env($|\.)' || true)"
if [ -n "$tracked_env" ]; then fail ".env file(s) tracked by git: $tracked_env"; else pass "no .env files tracked"; fi

# ---------------------------------------------------------------- doc drift (warnings)
echo "== AGENTS.md drift (warnings only)"
if [ -f AGENTS.md ]; then
  drift=0
  while read -r svc ip; do
    [ "$ip" = "NONE" ] && continue
    grep -q "\`$ip\`" AGENTS.md || { warn "$svc IP $ip not documented in AGENTS.md"; drift=1; }
  done <"$TMP/ips"
  for d in $(grep -oE '^\| `[a-z0-9_-]+`[[:space:]]+\| `[a-z0-9_-]+/`' AGENTS.md | grep -oE '`[a-z0-9_-]+/`' | tr -d '`/' | sort -u); do
    [ -f "$d/docker-compose.yml" ] || { warn "AGENTS.md documents stack '$d/' but $d/docker-compose.yml does not exist"; drift=1; }
  done
  for s in $STACKS; do
    grep -q "\`$s/\`" AGENTS.md || { warn "stack '$s/' not documented in AGENTS.md"; drift=1; }
    [ -f "$TMP/$s.json" ] || continue
    for img in $(jq -r '.services[].image' "$TMP/$s.json" | sort -u); do
      grep -qF "$img" AGENTS.md || { warn "$s image '$img' not mentioned verbatim in AGENTS.md"; drift=1; }
    done
  done
  caddy_subs="$(grep -oE 'host [a-z0-9-]+\.\{\$DOMAIN\}' caddy/Caddyfile | awk '{print $2}' | cut -d. -f1 | sort -u)"
  doc_subs="$(sed -n '/^\*\*Routing/,/^Any unmatched/p' AGENTS.md | grep -oE '^\| `[a-z0-9-]+`' | tr -d '|` ' | sort -u)"
  for sub in $caddy_subs; do
    printf '%s\n' "$doc_subs" | grep -qx "$sub" || { warn "Caddy route '$sub' missing from AGENTS.md routing table"; drift=1; }
  done
  for sub in $doc_subs; do
    printf '%s\n' "$caddy_subs" | grep -qx "$sub" || { warn "AGENTS.md routing table lists '$sub' but Caddyfile has no such route"; drift=1; }
  done
  [ "$drift" = 0 ] && pass "AGENTS.md matches compose files and Caddyfile"
else
  warn "AGENTS.md not found"
fi

echo
if [ "$FAILS" -gt 0 ]; then
  echo "RESULT: FAIL ($FAILS failure(s), $WARNS warning(s))"; exit 1
fi
echo "RESULT: PASS ($WARNS warning(s))"
