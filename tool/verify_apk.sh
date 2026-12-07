#!/usr/bin/env bash
# Checks that a release APK really contains the current Dart code.
#
# A Flutter release build can package a stale compiled snapshot (libapp.so)
# when its build cache is out of step: the APK gets the new version number but
# the old features. This script catches that before an APK is shared.
#
# Usage: tool/verify_apk.sh <app-release.apk> [previous-release.apk]
#
# 1. Every marker string below must be present in the APK's compiled code.
#    Add a string from each new user-facing feature when it ships.
# 2. If a previous APK is given, its compiled code must differ.
set -euo pipefail

apk="${1:?usage: tool/verify_apk.sh <apk> [previous-apk]}"
prev="${2:-}"

markers=(
  "Booking history"           # laundry booking history (1.0.0+7)
  "Show older bookings"       # laundry history paging
  "laundry_history"           # laundry history RPC
  "meeting-volume-button"     # meeting volume control, up to 200%
  "meeting_volume_percent"    # saved meeting volume
  "submit_support_request"    # in-app support requests
)

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

so="lib/arm64-v8a/libapp.so"
unzip -q -o -d "$work/new" "$apk" "$so"

fail=0
for m in "${markers[@]}"; do
  if grep -q -a -F "$m" "$work/new/$so"; then
    echo "ok       $m"
  else
    echo "MISSING  $m"
    fail=1
  fi
done

if [[ -n "$prev" ]]; then
  unzip -q -o -d "$work/old" "$prev" "$so"
  if cmp -s "$work/new/$so" "$work/old/$so"; then
    echo "STALE    compiled code is identical to $prev"
    fail=1
  else
    echo "ok       compiled code differs from $prev"
  fi
fi

if [[ $fail -ne 0 ]]; then
  echo "FAIL: this APK does not contain the current app code. Run flutter clean and rebuild."
  exit 1
fi
echo "PASS: APK contains the current app code."
