#!/usr/bin/env bash
# Prüft die Ausnahmen in .gitleaks.toml mit synthetischen Zeilen.
# Braucht gitleaks im PATH oder in $GITLEAKS (CI: bash gitleaks.sh make test) und jq.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
gitleaks=${GITLEAKS:-gitleaks}
command -v "$gitleaks" >/dev/null || { echo "gitleaks fehlt. Einrichtung: docs/einrichtung.md" >&2; exit 1; }
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT

# Zusammengesetzt, damit der Scan dieses Repositorys die Testmuster nicht selbst meldet.
google_key="AIza""SyD3m0Xq7Lr9Tz2Vb5Nc8Wk1Hj4Pf6Gs0Ue"
generic_key="s3cr3t""w0rdxq7lr9tz2vb5"

# erwartete Funde als "Regel:Wert" (sortiert, durch Leerzeichen getrennt, leer für keinen), zeile
expect() {
  printf '%s\n' "$2" >"$test_dir/zeile.md"
  "$gitleaks" dir --config "$repo/.gitleaks.toml" --no-banner --log-level error --exit-code 0 \
    --report-format json --report-path "$test_dir/report.json" "$test_dir/zeile.md" >/dev/null
  local found
  found=$(jq -r '[.[] | "\(.RuleID):\(.Secret)"] | sort | join(" ")' "$test_dir/report.json")
  [ "$found" = "$1" ] || { echo "FEHLER im Test: erwartet '$1', gefunden '$found': $2" >&2; exit 1; }
}

expect '' 'gcloud services api-keys list --project=musikkanal-202611'
expect '' 'gcloud services api-keys list --project="musikkanal-202611"'
expect '' 'gcloud services api-keys list --project musikkanal-202611'
# shellcheck disable=SC2016 # Backticks sind hier Markdown, keine Ersetzung.
expect '' 'Prüfen: `gcloud services api-keys list --project=musikkanal-202611`.'
expect '' 'gcloud services enable generativelanguage.googleapis.com --project=musikkanal-202611; echo ok'
expect "gcp-api-key:$google_key generic-api-key:$generic_key" \
  "gcloud services api-keys list --project=musikkanal-202611 --api-key=$generic_key --key=$google_key"
echo "gitleaks-Ausnahmen: ok"
