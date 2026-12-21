#!/bin/bash
# Stores $CLOUDKIT_MANAGEMENT_TOKEN for xcrun cktool on a CI runner.
#
# `cktool save-token` is documented as interactive (it prompts for the token), so the token is
# given on the command line when this cktool accepts that, and on stdin otherwise.
set -uo pipefail

: "${CLOUDKIT_MANAGEMENT_TOKEN:?CLOUDKIT_MANAGEMENT_TOKEN is not set}"
help=$(xcrun cktool save-token --help 2>&1 || true)
echo "$help"

try() {
  echo "Trying: cktool save-token $*"
  if printf '%s\n' "$CLOUDKIT_MANAGEMENT_TOKEN" | xcrun cktool save-token "$@" >/tmp/cktool-save.log 2>&1; then
    sed "s/${CLOUDKIT_MANAGEMENT_TOKEN}/***/g" /tmp/cktool-save.log
    echo "Token saved."
    exit 0
  fi
  sed "s/${CLOUDKIT_MANAGEMENT_TOKEN}/***/g" /tmp/cktool-save.log
}

if grep -q -- "--method" <<<"$help"; then
  try --type management --method keychain "$CLOUDKIT_MANAGEMENT_TOKEN"
  try --type management --method file "$CLOUDKIT_MANAGEMENT_TOKEN"
fi
try --type management "$CLOUDKIT_MANAGEMENT_TOKEN"
try --type management

echo "::error::cktool did not accept the management token. Check the CLOUDKIT_MANAGEMENT_TOKEN secret."
exit 1
