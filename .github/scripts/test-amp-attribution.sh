#!/usr/bin/env bash
# Exercise the matcher shared by the commit hook and both CI checks.
set -euo pipefail
. "$(dirname "$0")/attribution-lib.sh"

url=https://ampcode.com/threads/T-00000000-0000-0000-0000-000000000000
for line in "Amp-Thread-ID: $url" '  amp-thread-id: T-example' "$url" "Built in [this thread]($url)"; do
  if [[ $(printf '%s\n' "$line" | attribution_generated_lines) != "$line" ]]; then
    echo "Expected rejection: $line" >&2
    exit 1
  fi
done

for line in 'Document Amp-Thread-ID handling' 'See https://ampcode.com/docs' 'Screenshot: https://ampcode.com/user-content/artifacts/example.png'; do
  if [[ -n $(printf '%s\n' "$line" | attribution_generated_lines) ]]; then
    echo "Unexpected rejection: $line" >&2
    exit 1
  fi
done
