#!/bin/bash
# Input is a verified Developer ID ZIP with a single top-level app.
set -euo pipefail
profile=cyclops-notary
notary() {
  local action=$1
  shift
  xcrun notarytool "$action" "$@" --keychain-profile "$profile"
}
if [[ ${1:-} == --check ]]; then
  notary history -f json >/dev/null || {
    echo 'Check cyclops-notary API Key credentials and Apple connectivity.' >&2
    exit 1
  }
  exit 0
fi
[[ $# == 2 && -s "$1" ]] || exit 2
zip=$1
records=$2
digest=$(shasum -a 256 "$zip" | awk '{print $1}')
record="$records/$digest"
mkdir -p "$record"
if [[ ! -s "$record/id" ]]; then
  notary submit "$zip" --no-wait --no-progress -f json > "$record/submit.json"
  submission=$(plutil -extract id raw -o - "$record/submit.json")
  [[ -n "$submission" ]]
  printf '%s\n' "$submission" > "$record/id"
fi
submission=$(cat "$record/id")
echo "Apple submission $submission ($record)" >&2
notary wait "$submission" --timeout 30m -f json > "$record/wait.json" || echo 'Checking submission status…' >&2
notary info "$submission" -f json > "$record/info.json"
result=$(plutil -extract status raw -o - "$record/info.json")
echo "Apple notarization: $result" >&2
case "$result" in
  Accepted) ;;
  Invalid|Rejected)
    notary log "$submission" "$record/log.json" || true
    exit 1 ;;
  *) exit 1 ;;
esac
