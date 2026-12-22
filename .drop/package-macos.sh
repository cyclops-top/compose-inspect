#!/bin/bash
set -euo pipefail
team=ATGRERF43Y
id=top.cyclops.compscope
root="$PWD/macOS/build.noindex/drop"
mkdir -p "$root/notarized"
mkdir "$root/lock" || { echo 'Drop build already locked' >&2; exit 1; }
trap 'rmdir "$root/lock"' EXIT
if [[ ${1:-} == --resume ]]; then
  out="$root/$(cat "$root/pending")"
  [[ -s "$out/submission.zip" ]]
elif [[ $# == 0 ]]; then
  out=$(mktemp -d "$root/run.XXXXXX")
else
  exit 2
fi
final_zip="$root/notarized/CompScope-macOS.zip"
if [[ -f "$final_zip" ]]; then
  mv "$final_zip" "$root/previous.zip"
fi
bash .drop/notarize.sh --check
work=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf "$work"; rmdir "$root/lock"' EXIT
submission="$out/submission.zip"
if [[ ${1:-} == --resume ]]; then
  ditto -x -k "$submission" "$work/export"
else
  archive="$out/CompScope.xcarchive"
  xcodebuild -project macOS/ComposeInspect.xcodeproj -scheme CompScope -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath macOS/build.noindex/Xcode \
    -archivePath "$archive" DEVELOPMENT_TEAM="$team" archive
  cat >"$work/options.plist" <<PLIST
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>destination</key><string>export</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$team</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
    -exportOptionsPlist "$work/options.plist" -allowProvisioningUpdates
fi

verify() {
  local info
  codesign --verify --deep --strict --all-architectures "$1"
  info=$(codesign -dvv "$1" 2>&1)
  echo "$info" >&2
  grep -Fxq "TeamIdentifier=$team" <<<"$info"
  grep -Fxq "Identifier=$2" <<<"$info"
  grep -q '^Authority=Developer ID Application:' <<<"$info"
  grep -q '^Timestamp=' <<<"$info"
  grep -q 'flags=.*runtime' <<<"$info"
}
app="$work/export/CompScope.app"
verify "$app" "$id"
if [[ ${1:-} != --resume ]]; then
  ditto -c -k --keepParent "$app" "$work/submission.zip"
  mv "$work/submission.zip" "$submission"
  basename "$out" > "$root/pending"
fi
bash .drop/notarize.sh "$submission" "$out/notary"
xcrun stapler staple "$app"
ditto -c -k --keepParent "$app" "$work/CompScope-macOS.zip"
ditto -x -k "$work/CompScope-macOS.zip" "$work/check"
final="$work/check/CompScope.app"
verify "$final" "$id"
xcrun stapler validate "$final"
assessment=$(LC_ALL=C spctl --assess --type execute -vv "$final" 2>&1) || {
  echo "$assessment" >&2
  exit 1
}
echo "$assessment" >&2
grep -Fxq 'source=Notarized Developer ID' <<<"$assessment"
mv "$work/CompScope-macOS.zip" "$final_zip"
rm -f "$root/pending"
