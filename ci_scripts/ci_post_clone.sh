#!/bin/sh
set -eu

[ -n "${HEELER_TESTFLIGHT:-}" ] || exit 0
cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing checkout path}"
HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 brew install --quiet gh python@3.12
python3.12 -u scripts/testflight.py cloud-init
