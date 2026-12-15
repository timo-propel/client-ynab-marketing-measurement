#!/usr/bin/env bash
set -euo pipefail

readonly PROJECT_ID="propel-ynab-rt"
readonly SECRET_ID="id-hash-salt"

for command in awk gcloud openssl; do
  if ! command -v "${command}" >/dev/null 2>&1; then
    printf 'Required command not found: %s\n' "${command}" >&2
    exit 1
  fi
done

gcloud secrets describe "${SECRET_ID}" \
  --project="${PROJECT_ID}" \
  --format='none()'

set +e
gcloud secrets versions list "${SECRET_ID}" \
  --project="${PROJECT_ID}" \
  --limit=1 \
  --format='value(name)' |
  awk 'NF { found = 1 } END { exit found ? 42 : 0 }'
list_status=$?
set -e

case "${list_status}" in
  0)
    ;;
  42)
    printf 'Refusing to create a salt: %s already has a version.\n' "${SECRET_ID}" >&2
    exit 1
    ;;
  *)
    printf 'Could not verify that %s has no versions.\n' "${SECRET_ID}" >&2
    exit "${list_status}"
    ;;
esac

openssl rand 32 |
  gcloud secrets versions add "${SECRET_ID}" \
    --project="${PROJECT_ID}" \
    --data-file=- \
    --format='value(name)'
