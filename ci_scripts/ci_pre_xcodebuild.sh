#!/bin/sh
set -eu

[ -n "${HEELER_TESTFLIGHT:-}" ] || exit 0
[ "${CI_XCODEBUILD_ACTION:-}" = archive ] || exit 0
cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing checkout path}"
make verify-ssh-artifacts
python3.12 -u scripts/testflight.py cloud-configure
