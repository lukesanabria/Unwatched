#!/bin/bash
# Stores $CLOUDKIT_MANAGEMENT_TOKEN for xcrun cktool on a CI runner (in ~/.config/cktool,
# removed again at the end of the job).
set -euo pipefail
: "${CLOUDKIT_MANAGEMENT_TOKEN:?CLOUDKIT_MANAGEMENT_TOKEN is not set}"
xcrun cktool save-token "$CLOUDKIT_MANAGEMENT_TOKEN" --type management --method file --force
