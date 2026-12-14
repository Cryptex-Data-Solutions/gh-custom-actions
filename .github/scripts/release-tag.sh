#!/usr/bin/env bash
#
# release-tag.sh - tag HEAD with the next vX.Y.Z and move the floating vX tag.
#
# Usage: .github/scripts/release-tag.sh [--dry-run] [--bump auto|patch|minor|major] [--remote NAME]
#
#   --dry-run   print what would be tagged/pushed, change nothing (safe locally)
#   --bump      auto (default) reads the HEAD commit message; anything else overrides it
#   --remote    remote to push tags to (default: origin)
#
# Rules (auto mode, from the HEAD commit subject + body):
#   "type!: ..." or a "BREAKING CHANGE:" footer -> major
#   feat                                        -> minor
#   fix, perf                                   -> patch
#   anything else (chore, docs, ci, ...)        -> no release, exit 0
#
# Tags are lightweight (matches the existing v1.0.0, v1.1.0, v1.2.0 tags).
# Needs full history and tags: checkout with fetch-depth: 0 and fetch-tags: true.

set -euo pipefail

DRY_RUN=false
BUMP="auto"
REMOTE="origin"

log() { echo "release-tag: $*"; }
die() { echo "release-tag: ERROR: $*" >&2; exit 1; }

RULESET_HINT="The tag push was rejected. If the repo has the tag ruleset 'protect-version-tags' (refs/tags/v*, Admin role only), only its bypass actors can push v* tags. Check the release App is installed on this repo and is a bypass actor on that ruleset, and that the 'release' environment holds its credentials. See RELEASING.md."

# check_major_tag MAJOR_TAG
# Sets OLD_MAJOR_SHA ("" when the tag does not exist locally).
# Dies if HEAD is not a descendant of the existing tag (never move a tag backwards).
check_major_tag() {
  local major_tag="$1"
  OLD_MAJOR_SHA=""
  if git rev-parse -q --verify "refs/tags/$major_tag" >/dev/null; then
    OLD_MAJOR_SHA="$(git rev-parse "refs/tags/${major_tag}^{commit}")"
    if [[ "$OLD_MAJOR_SHA" == "$HEAD_SHA" ]]; then
      log "$major_tag already points at HEAD $HEAD_SHORT"
    elif git merge-base --is-ancestor "$OLD_MAJOR_SHA" "$HEAD_SHA"; then
      log "$major_tag currently at ${OLD_MAJOR_SHA:0:7}, HEAD is a descendant: will move it forward"
    else
      die "HEAD $HEAD_SHORT is not a descendant of $major_tag (${OLD_MAJOR_SHA:0:7}); refusing to move $major_tag backwards or sideways"
    fi
  else
    log "$major_tag does not exist yet: will create it at $HEAD_SHORT"
  fi
}

# push_major_tag MAJOR_TAG
# Moves (or creates) the floating tag at HEAD and pushes it with a lease on the
# old value. Uses OLD_MAJOR_SHA from check_major_tag.
push_major_tag() {
  local major_tag="$1"
  git tag -f "$major_tag" "$HEAD_SHA" >/dev/null
  log "moved local tag $major_tag to $HEAD_SHORT"
  # Expected old value is empty when the tag does not exist: the lease then
  # means "only succeed if the remote tag is still absent".
  log "pushing $major_tag to $REMOTE (lease expects '${OLD_MAJOR_SHA:-<absent>}')"
  if ! git push --force-with-lease="refs/tags/${major_tag}:${OLD_MAJOR_SHA}" "$REMOTE" "refs/tags/$major_tag"; then
    echo "::error title=Major tag push rejected::$RULESET_HINT (or remote $major_tag changed since checkout: re-run)" >&2
    die "$major_tag was NOT moved. $RULESET_HINT (or remote $major_tag changed since checkout: re-run)"
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --bump)    BUMP="${2:-}"; shift 2 ;;
    --remote)  REMOTE="${2:-}"; shift 2 ;;
    *)         die "unknown argument: $1" ;;
  esac
done

case "$BUMP" in
  auto|patch|minor|major) ;;
  *) die "invalid bump '$BUMP' (expected auto|patch|minor|major)" ;;
esac

if [[ "$DRY_RUN" == "true" ]]; then
  log "DRY RUN: nothing will be created or pushed"
fi

HEAD_SHA="$(git rev-parse HEAD)"
HEAD_SHORT="$(git rev-parse --short HEAD)"
log "HEAD is $HEAD_SHORT"

# ---- 1. Idempotency: does HEAD already carry a vX.Y.Z tag? ----
SEMVER_RE='^v[0-9]+\.[0-9]+\.[0-9]+$'
EXISTING_ON_HEAD="$(git tag --points-at HEAD | grep -E "$SEMVER_RE" || true)"
if [[ -n "$EXISTING_ON_HEAD" ]]; then
  HEAD_TAG="$(echo "$EXISTING_ON_HEAD" | sort -V | tail -n 1)"
  log "HEAD $HEAD_SHORT already tagged $HEAD_TAG, no new version needed"
  # A previous run may have pushed vX.Y.Z but failed to move vX. Repair it.
  HEAD_MAJOR_TAG="${HEAD_TAG%%.*}"
  check_major_tag "$HEAD_MAJOR_TAG"
  if [[ "$OLD_MAJOR_SHA" == "$HEAD_SHA" ]]; then
    log "nothing to do"
    exit 0
  fi
  if [[ -n "$OLD_MAJOR_SHA" ]]; then
    log "repairing lagging $HEAD_MAJOR_TAG: ${OLD_MAJOR_SHA:0:7} -> $HEAD_SHORT"
  else
    log "repairing missing $HEAD_MAJOR_TAG: creating at $HEAD_SHORT"
  fi
  if [[ "$DRY_RUN" == "true" ]]; then
    log "DRY RUN: would move $HEAD_MAJOR_TAG to $HEAD_SHORT with --force-with-lease=refs/tags/${HEAD_MAJOR_TAG}:${OLD_MAJOR_SHA}"
    exit 0
  fi
  push_major_tag "$HEAD_MAJOR_TAG"
  log "done: $HEAD_MAJOR_TAG now at $HEAD_SHORT"
  exit 0
fi

# ---- 2. Find the latest vX.Y.Z tag ----
LATEST_TAG="$(git tag --list 'v*' | grep -E "$SEMVER_RE" | sort -V | tail -n 1 || true)"
if [[ -z "$LATEST_TAG" ]]; then
  LATEST_TAG="v0.0.0"
  log "no existing vX.Y.Z tag found, starting from $LATEST_TAG"
else
  log "latest release tag is $LATEST_TAG"
fi

# ---- 3. Decide the bump ----
SUBJECT="$(git log -1 --format=%s HEAD)"
MESSAGE="$(git log -1 --format=%B HEAD)"
log "HEAD subject: $SUBJECT"

if [[ "$BUMP" == "auto" ]]; then
  # Conventional commit subject: type(scope)!: description
  CC_RE='^([a-zA-Z]+)(\([^)]*\))?(!)?:[[:space:]]'
  BREAKING_FOOTER_RE='^BREAKING[ -]CHANGE:'
  TYPE=""
  BANG=""
  if [[ "$SUBJECT" =~ $CC_RE ]]; then
    TYPE="$(echo "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
    BANG="${BASH_REMATCH[3]}"
  fi

  if [[ -n "$BANG" ]]; then
    BUMP="major"
    log "decision: major (subject has '!' after type '$TYPE')"
  elif echo "$MESSAGE" | grep -Eq "$BREAKING_FOOTER_RE"; then
    BUMP="major"
    log "decision: major (message has a BREAKING CHANGE: footer)"
  elif [[ "$TYPE" == "feat" ]]; then
    BUMP="minor"
    log "decision: minor (type is feat)"
  elif [[ "$TYPE" == "fix" || "$TYPE" == "perf" ]]; then
    BUMP="patch"
    log "decision: patch (type is $TYPE)"
  else
    if [[ -z "$TYPE" ]]; then
      log "decision: no release (subject is not a conventional commit)"
    else
      log "decision: no release (type '$TYPE' does not trigger a release)"
    fi
    exit 0
  fi
else
  log "decision: $BUMP (manual override, commit message ignored)"
fi

# ---- 4. Compute the new version ----
VERSION="${LATEST_TAG#v}"
MAJOR="${VERSION%%.*}"
REST="${VERSION#*.}"
MINOR="${REST%%.*}"
PATCH="${REST#*.}"

case "$BUMP" in
  major) MAJOR=$((MAJOR + 1)); MINOR=0; PATCH=0 ;;
  minor) MINOR=$((MINOR + 1)); PATCH=0 ;;
  patch) PATCH=$((PATCH + 1)) ;;
esac

NEW_TAG="v${MAJOR}.${MINOR}.${PATCH}"
MAJOR_TAG="v${MAJOR}"
log "next version: $LATEST_TAG -> $NEW_TAG (floating tag: $MAJOR_TAG)"

if git rev-parse -q --verify "refs/tags/$NEW_TAG" >/dev/null; then
  die "tag $NEW_TAG already exists but not on HEAD - refusing to move it"
fi

# ---- 5. Check the floating major tag is only ever moved forward ----
check_major_tag "$MAJOR_TAG"

# ---- 6. Dry run stops here ----
if [[ "$DRY_RUN" == "true" ]]; then
  log "DRY RUN: would create lightweight tag $NEW_TAG at $HEAD_SHORT and push it to $REMOTE"
  log "DRY RUN: would move $MAJOR_TAG to $HEAD_SHORT with --force-with-lease=refs/tags/${MAJOR_TAG}:${OLD_MAJOR_SHA}"
  exit 0
fi

# ---- 7. Create and publish the tags ----
git tag "$NEW_TAG" "$HEAD_SHA"
log "created local tag $NEW_TAG"

log "pushing $NEW_TAG to $REMOTE"
if ! git push "$REMOTE" "refs/tags/$NEW_TAG"; then
  echo "::error title=Tag push rejected::$RULESET_HINT" >&2
  die "$RULESET_HINT"
fi

# If this fails, $NEW_TAG is already pushed; re-running repairs the major tag.
push_major_tag "$MAJOR_TAG"

log "done: $NEW_TAG and $MAJOR_TAG both at $HEAD_SHORT"
