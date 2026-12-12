#!/usr/bin/env bash
# Add trusted checksums for a Terraform version. HUMAN, LOCAL USE ONLY - never run in CI.
#
# Usage: terraform-setup/scripts/add-version.sh <version> [--allow-post-incident]
#
# Requires: gpg, curl, jq, diff, and (preferred) an authenticated gh CLI.
#
# What it does, in order:
#   1. Checks the release date on GitHub; refuses releases on/after the
#      HCSEC-2026-64 incident date (2026-12-05) unless --allow-post-incident.
#   2. Imports the committed hashicorp.asc into a throwaway GNUPGHOME and
#      checks the primary key fingerprint against the hard-coded one.
#   3. Downloads terraform_<v>_SHA256SUMS(.sig) and verifies the signature
#      (GOODSIG + VALIDSIG whose primary fingerprint is the hard-coded one).
#   4. Compares the sums with the newest Wayback Machine snapshot taken before
#      2026-12-05. MISMATCH aborts. No snapshot warns loudly and continues.
#      Any network/HTTP error talking to the Wayback Machine FAILS the script
#      (it is never silently treated as "no snapshot").
#   5. Writes checksums/terraform_<v>_SHA256SUMS (the downloaded file, verbatim).
#      Refuses to overwrite an existing file that has different content.
set -euo pipefail

EXPECTED_FPR="C874011F0AB405110D02105534365D9472D7468F"
EXPECTED_FPR_DISPLAY="C874 011F 0AB4 0511 0D02 1055 3436 5D94 72D7 468F"
# The signing subkey HashiCorp has used since 2021. A signature from any other
# subkey (even one that chains to the primary key) is refused.
EXPECTED_SIGNING_FPR="374EC75B485913604A831CC7C820C6D5CD27AB87"
EXPECTED_SIGNING_FPR_DISPLAY="374E C75B 4859 1360 4A83 1CC7 C820 C6D5 CD27 AB87"
INCIDENT_DATE="2026-12-05"
INCIDENT_CUTOFF_TS="20261204235959"   # last Wayback timestamp considered pre-incident

usage() {
  echo "Usage: $0 <version> [--allow-post-incident]" >&2
  exit 2
}

VERSION=""
ALLOW_POST_INCIDENT=0
for arg in "$@"; do
  case "$arg" in
    --allow-post-incident) ALLOW_POST_INCIDENT=1 ;;
    -*) echo "Unknown option: $arg" >&2; usage ;;
    *)
      if [[ -n "$VERSION" ]]; then usage; fi
      VERSION="$arg"
      ;;
  esac
done
[[ -n "$VERSION" ]] || usage
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "ERROR: version '${VERSION}' must look like 1.13.4" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACTION_DIR="$(dirname "$SCRIPT_DIR")"
KEY_FILE="${ACTION_DIR}/hashicorp.asc"
OUT_DIR="${ACTION_DIR}/checksums"
OUT_FILE="${OUT_DIR}/terraform_${VERSION}_SHA256SUMS"

BASE_URL="https://releases.hashicorp.com/terraform/${VERSION}"
SUMS_NAME="terraform_${VERSION}_SHA256SUMS"
SUMS_URL="${BASE_URL}/${SUMS_NAME}"
SIG_URL="${BASE_URL}/${SUMS_NAME}.sig"

for tool in gpg curl jq diff; do
  command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: required tool '${tool}' not found" >&2; exit 1; }
done
[[ -f "$KEY_FILE" ]] || { echo "ERROR: ${KEY_FILE} not found" >&2; exit 1; }

# ---- 1. Release date ---------------------------------------------------------
echo "== 1. Release date check"
release_json=""
if command -v gh >/dev/null 2>&1 && release_json="$(gh api "repos/hashicorp/terraform/releases/tags/v${VERSION}" 2>/dev/null)"; then
  echo "(via gh api)"
else
  echo "(gh unavailable or failed, falling back to curl api.github.com)"
  release_json="$(curl -fsSL -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/hashicorp/terraform/releases/tags/v${VERSION}")" || {
    echo "ERROR: could not find GitHub release v${VERSION} of hashicorp/terraform" >&2
    exit 1
  }
fi
published_at="$(printf '%s' "$release_json" | jq -r '.published_at // empty')"
if [[ -z "$published_at" ]]; then
  echo "ERROR: release v${VERSION} has no published_at (not found or draft)" >&2
  exit 1
fi
echo "published_at: ${published_at}"
published_day="${published_at%%T*}"
# ISO dates compare correctly as strings.
if [[ ! "$published_day" < "$INCIDENT_DATE" ]]; then
  if [[ "$ALLOW_POST_INCIDENT" -eq 1 ]]; then
    echo "WARNING: release is on/after ${INCIDENT_DATE} (HCSEC-2026-64); continuing because --allow-post-incident was given."
  else
    echo "ERROR: release ${VERSION} was published ${published_at}, on/after ${INCIDENT_DATE} (HCSEC-2026-64). Refusing. Use --allow-post-incident only once HashiCorp confirms credential rotation is complete." >&2
    exit 1
  fi
fi

# ---- 2. Throwaway keyring + fingerprint pin ---------------------------------
echo "== 2. Importing pinned HashiCorp key into a throwaway keyring"
GNUPGHOME="$(mktemp -d)"
export GNUPGHOME
WORK_DIR="$(mktemp -d)"
cleanup() { rm -rf "$GNUPGHOME" "$WORK_DIR"; }
trap cleanup EXIT

gpg --batch --quiet --import "$KEY_FILE"
primary_fpr="$(gpg --batch --with-colons --fingerprint --list-keys 2>/dev/null | awk -F: '$1=="pub"{p=1;next} p && $1=="fpr"{print $10; exit}')"
if [[ "$primary_fpr" != "$EXPECTED_FPR" ]]; then
  echo "ERROR: hashicorp.asc primary fingerprint is '${primary_fpr}', expected ${EXPECTED_FPR}" >&2
  exit 1
fi
echo "key fingerprint OK: ${EXPECTED_FPR_DISPLAY}"

# ---- 3. Download + verify signature ------------------------------------------
echo "== 3. Downloading and verifying SHA256SUMS signature"
echo "GET ${SUMS_URL}"
curl -fsSL -o "${WORK_DIR}/${SUMS_NAME}" "$SUMS_URL"
echo "GET ${SIG_URL}"
curl -fsSL -o "${WORK_DIR}/${SUMS_NAME}.sig" "$SIG_URL"

gpg_status="$(gpg --batch --status-fd 1 --verify "${WORK_DIR}/${SUMS_NAME}.sig" "${WORK_DIR}/${SUMS_NAME}" 2>/dev/null)" || {
  echo "ERROR: gpg --verify failed. Status output:" >&2
  printf '%s\n' "$gpg_status" >&2
  exit 1
}
if ! printf '%s\n' "$gpg_status" | grep -q '^\[GNUPG:\] GOODSIG '; then
  echo "ERROR: no GOODSIG in gpg status output:" >&2
  printf '%s\n' "$gpg_status" >&2
  exit 1
fi
# VALIDSIG <fpr> <date> <ts> <expire> <ver> <res> <pk-algo> <hash-algo> <class> <primary-fpr>
sig_primary_fpr="$(printf '%s\n' "$gpg_status" | awk '$1=="[GNUPG:]" && $2=="VALIDSIG"{print $NF; exit}')"
if [[ "$sig_primary_fpr" != "$EXPECTED_FPR" ]]; then
  echo "ERROR: VALIDSIG primary fingerprint is '${sig_primary_fpr}', expected ${EXPECTED_FPR}" >&2
  printf '%s\n' "$gpg_status" >&2
  exit 1
fi
sig_signing_fpr="$(printf '%s\n' "$gpg_status" | awk '$1=="[GNUPG:]" && $2=="VALIDSIG"{print $3; exit}')"
if [[ "$sig_signing_fpr" != "$EXPECTED_SIGNING_FPR" ]]; then
  echo "ERROR: signed by subkey '${sig_signing_fpr}', expected signing subkey ${EXPECTED_SIGNING_FPR}" >&2
  printf '%s\n' "$gpg_status" >&2
  exit 1
fi
echo "signature: GOOD, primary key ${EXPECTED_FPR_DISPLAY}, signing subkey ${EXPECTED_SIGNING_FPR_DISPLAY}"

# ---- 4. Wayback cross-check ---------------------------------------------------
# CDX API: results are sorted oldest to newest; a negative limit returns the
# LAST N rows, so limit=-1 is the newest snapshot matching the filters.
# With output=json the first row is the field-name header, so we take the last row.
# Any curl/HTTP/jq failure here is fatal on purpose: an error must never be
# reported as "no pre-incident snapshot".
echo "== 4. Wayback Machine cross-check (newest snapshot before 2026-12-05)"
cdx_url="https://web.archive.org/cdx/search/cdx?url=${SUMS_URL}&to=${INCIDENT_CUTOFF_TS}&filter=statuscode:200&output=json&limit=-1"
echo "GET ${cdx_url}"
cdx_body="$(curl -fsSL "$cdx_url")" || {
  echo "ERROR: Wayback CDX request failed. Not treating this as 'no snapshot'. Retry later." >&2
  exit 1
}
# Empty body means the CDX API found no rows; anything else must parse as JSON.
snapshot_ts=""
if [[ -n "$cdx_body" ]]; then
  snapshot_ts="$(printf '%s' "$cdx_body" | jq -r 'if length > 1 then .[-1][1] else empty end')" || {
    echo "ERROR: could not parse Wayback CDX response:" >&2
    printf '%s\n' "$cdx_body" >&2
    exit 1
  }
fi

wayback_result=""
if [[ -z "$snapshot_ts" ]]; then
  wayback_result="NO PRE-INCIDENT SNAPSHOT"
  echo "################################################################"
  echo "#  NO PRE-INCIDENT SNAPSHOT                                    #"
  echo "#  Wayback has no capture of ${SUMS_NAME}"
  echo "#  from before 2026-12-05. The signature check passed, but there"
  echo "#  is no independent pre-incident copy to compare against."
  echo "#  Note this in the PR description so the reviewer can decide."
  echo "################################################################"
  snapshot_ts="none"
else
  wb_url="https://web.archive.org/web/${snapshot_ts}id_/${SUMS_URL}"
  echo "snapshot: ${snapshot_ts}"
  echo "GET ${wb_url}"
  curl -fsSL -o "${WORK_DIR}/wayback_SHA256SUMS" "$wb_url" || {
    echo "ERROR: Wayback snapshot fetch failed. Not treating this as 'no snapshot'. Retry later." >&2
    exit 1
  }
  if diff -u "${WORK_DIR}/wayback_SHA256SUMS" "${WORK_DIR}/${SUMS_NAME}"; then
    wayback_result="MATCH"
    echo "################################################################"
    echo "#  MATCH: current SHA256SUMS is identical to the pre-incident  #"
    echo "#  Wayback snapshot ${snapshot_ts}"
    echo "################################################################"
  else
    echo "################################################################" >&2
    echo "#  MISMATCH: current SHA256SUMS DIFFERS from the pre-incident  #" >&2
    echo "#  Wayback snapshot ${snapshot_ts}. Nothing written.           #" >&2
    echo "################################################################" >&2
    exit 1
  fi
fi

# ---- 5. Write checksums file --------------------------------------------------
echo "== 5. Writing checksums file"
mkdir -p "$OUT_DIR"
if [[ -e "$OUT_FILE" ]]; then
  if cmp -s "$OUT_FILE" "${WORK_DIR}/${SUMS_NAME}"; then
    echo "${OUT_FILE} already exists with identical content; nothing to do."
  else
    echo "ERROR: ${OUT_FILE} already exists with DIFFERENT content. Refusing to overwrite. Sums files are never changed or deleted; investigate." >&2
    exit 1
  fi
else
  cp "${WORK_DIR}/${SUMS_NAME}" "$OUT_FILE"
  echo "wrote ${OUT_FILE}"
fi

# ---- Summary ------------------------------------------------------------------
echo
echo "---------------- paste into the PR description ----------------"
echo "Terraform version:    ${VERSION}"
echo "Release published_at: ${published_at}"
echo "Signing fingerprint:  ${EXPECTED_FPR_DISPLAY} (GOODSIG + VALIDSIG verified)"
echo "Signing subkey:       ${EXPECTED_SIGNING_FPR_DISPLAY}"
echo "Wayback cross-check:  ${wayback_result} (snapshot: ${snapshot_ts})"
echo "File written:         terraform-setup/checksums/${SUMS_NAME}"
echo "---------------------------------------------------------------"
