#!/usr/bin/env bash
# =============================================================================
# tests/lint/check-no-retired-names.sh
# ShopnoOS - Lint: No retired project names
#
# PURPOSE:
#   The project was once called "Abrar Linux". Files still carrying that name
#   (for example sysctl/sshd drop-ins named 90-abrar-core.conf, #141) ship the
#   wrong brand. check-no-hardcoded-names.sh looks for the current name only
#   and skips edition hooks, so it can't catch this.
#
# WHAT IS CHECKED:
#   Every text file in the working tree, as a whole word and case-insensitive
#   (so "abrar-core" and "Abrar Linux" match, a longer word containing it
#   doesn't). The working tree is scanned, not only tracked files, because
#   release ISOs are built from a local checkout (ADR-006).
#   Skipped: .git/, build/, binary files, CHANGELOG.md (history may name the
#   old brand) and this script.
#
# EXIT CODES:
#   0 - no retired name found
#   1 - retired name found
#
# USAGE:
#   ./tests/lint/check-no-retired-names.sh [--repo-root <path>]
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo-root) REPO_ROOT="$(cd "$2" && pwd)"; shift 2 ;;
        -h|--help)   sed -n '2,26p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *)           echo "unknown argument: $1" >&2; exit 1 ;;
    esac
done

cd "${REPO_ROOT}"

RETIRED_NAMES=(abrar)

hits=""
for name in "${RETIRED_NAMES[@]}"; do
    found="$(grep -rIniw \
        --exclude-dir=.git --exclude-dir=build \
        --exclude=CHANGELOG.md --exclude="$(basename "${BASH_SOURCE[0]}")" \
        -- "${name}" . || true)"
    [[ -n "${found}" ]] && hits+="${found}"$'\n'
done

if [[ -n "${hits}" ]]; then
    echo "Retired project name found (use the DISTRO_* brand variables or the current name):" >&2
    printf '%s' "${hits}" | sed 's|^\./|  |' >&2
    exit 1
fi

echo "No retired project names found."
