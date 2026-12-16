#!/usr/bin/env bash
# Guard the long-lived OCI deployment checkout before deploying.
#
# Usage:
#   oci-deploy-checkout-guard.sh <checkout-directory>
#
# Environment overrides:
#   DEPLOY_REMOTE        git remote to fetch (default: origin)
#   DEPLOY_BRANCH        branch to deploy (default: main)
#   DEPLOY_CONFIG_PATH   ignored production config (default: .env.production)
#
# The guard never resets, force-checks-out, stashes, or discards local work.
# It fetches the deploy branch, captures FETCH_HEAD immediately, and moves the
# working tree directly to that exact commit with Git's overwrite protection
# (--no-overwrite-ignore). Local main is only created at the fetched commit or
# fast-forwarded to it. The deployment job must skip its upload and deploy
# steps when this script exits non-zero.

set -euo pipefail

# CI has no terminal for credential prompts. Fail with diagnostics instead.
export GIT_TERMINAL_PROMPT=0

EXIT_USAGE=10
EXIT_DIRTY=11
EXIT_FETCH=12
EXIT_TARGET=13
EXIT_DETACHED=14
EXIT_DIVERGED=16
EXIT_CONFIG_COLLISION=17
EXIT_UPDATE=18
EXIT_CONFIG_CHANGED=19
EXIT_BRANCH_CHECKED_OUT=20
EXIT_REF_RACE=21

CHECKOUT_DIR=${1:-}
REMOTE=${DEPLOY_REMOTE:-origin}
BRANCH=${DEPLOY_BRANCH:-main}
CONFIG_PATH=${DEPLOY_CONFIG_PATH:-.env.production}

TARGET_SHA=""
CURRENT_HEAD=""
CURRENT_BRANCH=""
LOCAL_BRANCH_SHA=""
REF_UPDATED=0
REF_CREATED=0
WORKTREE_MOVED=0

usage() {
  cat <<'EOF'
Usage: oci-deploy-checkout-guard.sh <checkout-directory>

Fails closed unless the checkout is clean, the deploy branch can be fetched,
and the checkout can move to the exact fetched commit without overwriting
ignored local files or discarding local commits.
EOF
}

log() {
  printf '[deploy-guard] %s\n' "$*"
}

print_diagnostics() {
  local head branch main_sha counts ahead behind other_worktree other_head
  printf '\n[deploy-guard] diagnostics\n' >&2
  printf '  time: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >&2
  printf '  checkout: %s\n' "${CHECKOUT_DIR:-<unset>}" >&2
  printf '  remote/branch: %s/%s\n' "$REMOTE" "$BRANCH" >&2
  printf '  target: %s\n' "${TARGET_SHA:-<unavailable>}" >&2

  if [[ -n "${CHECKOUT_DIR:-}" && -d "$CHECKOUT_DIR" ]] &&
    git -C "$CHECKOUT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    head=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet HEAD 2>/dev/null || true)
    branch=$(git -C "$CHECKOUT_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
    printf '  current head: %s\n' "${head:-<none>}" >&2
    if [[ -n "$branch" ]]; then
      printf '  current branch: %s\n' "$branch" >&2
    else
      printf '  current branch: (detached)\n' >&2
    fi

    main_sha=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" 2>/dev/null || true)
    printf '  local %s: %s\n' "$BRANCH" "${main_sha:-<missing>}" >&2
    other_worktree=$(find_other_worktree_for_branch 2>/dev/null || true)
    if [[ -n "$other_worktree" ]]; then
      other_head=$(git -C "$other_worktree" rev-parse --verify --quiet HEAD 2>/dev/null || true)
      printf '  local %s checked out at: %s (HEAD %s)\n' \
        "$BRANCH" "$other_worktree" "${other_head:-<unknown>}" >&2
    fi
    if [[ -z "$main_sha" ]]; then
      printf '  local %s vs target (ahead/behind): unavailable (local %s is missing)\n' \
        "$BRANCH" "$BRANCH" >&2
    elif [[ -z "$TARGET_SHA" ]]; then
      printf '  local %s vs target (ahead/behind): unavailable (target has not been fetched)\n' \
        "$BRANCH" >&2
    else
      counts=$(git -C "$CHECKOUT_DIR" rev-list --left-right --count \
        "refs/heads/$BRANCH...$TARGET_SHA" 2>/dev/null || true)
      if [[ -n "$counts" ]]; then
        read -r ahead behind <<<"$counts"
        printf '  local %s vs target (ahead/behind): %s %s\n' \
          "$BRANCH" "$ahead" "$behind" >&2
      else
        printf '  local %s vs target (ahead/behind): unavailable (target is not available locally)\n' \
          "$BRANCH" >&2
      fi
    fi

    printf '  status:\n' >&2
    git -C "$CHECKOUT_DIR" status --short --branch 2>/dev/null | sed 's/^/    /' >&2 || true
  fi

  printf '[deploy-guard] deployment must be skipped until this is resolved\n' >&2
}

fail() {
  local code=$1
  shift
  printf '[deploy-guard] ERROR: %s\n' "$*" >&2
  print_diagnostics
  exit "$code"
}

validate_arguments() {
  if [[ -z "$CHECKOUT_DIR" ]]; then
    usage >&2
    exit "$EXIT_USAGE"
  fi
  if [[ $# -gt 1 ]]; then
    usage >&2
    exit "$EXIT_USAGE"
  fi
  git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 ||
    fail "$EXIT_USAGE" "invalid branch name: $BRANCH"
  if [[ ! "$REMOTE" =~ ^[A-Za-z0-9._-]+$ ]]; then
    fail "$EXIT_USAGE" "invalid remote name: $REMOTE"
  fi
  if [[ "$CONFIG_PATH" == /* || "$CONFIG_PATH" == *..* || -z "$CONFIG_PATH" ]]; then
    fail "$EXIT_USAGE" "config path must be a relative path inside the checkout: $CONFIG_PATH"
  fi
}

validate_checkout() {
  [[ -d "$CHECKOUT_DIR" ]] || fail "$EXIT_USAGE" "checkout directory does not exist: $CHECKOUT_DIR"
  CHECKOUT_DIR=$(cd -- "$CHECKOUT_DIR" && pwd -P) ||
    fail "$EXIT_USAGE" "cannot resolve checkout directory"

  local top
  top=$(git -C "$CHECKOUT_DIR" rev-parse --show-toplevel 2>/dev/null) ||
    fail "$EXIT_USAGE" "not a git checkout: $CHECKOUT_DIR"
  top=$(cd -- "$top" && pwd -P) || fail "$EXIT_USAGE" "cannot resolve repository root"
  [[ "$top" == "$CHECKOUT_DIR" ]] ||
    fail "$EXIT_USAGE" "refusing to run: $CHECKOUT_DIR is not the repository root ($top)"

  [[ "$(git -C "$CHECKOUT_DIR" rev-parse --is-bare-repository)" == "false" ]] ||
    fail "$EXIT_USAGE" "refusing to run in a bare repository"
  [[ "$(git -C "$CHECKOUT_DIR" rev-parse --is-inside-work-tree)" == "true" ]] ||
    fail "$EXIT_USAGE" "refusing to run outside a work tree"
  git -C "$CHECKOUT_DIR" remote get-url "$REMOTE" >/dev/null 2>&1 ||
    fail "$EXIT_USAGE" "remote '$REMOTE' is not configured"
}

resolve_state() {
  CURRENT_HEAD=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet HEAD 2>/dev/null) ||
    fail "$EXIT_UPDATE" "checkout has no HEAD commit"
  CURRENT_BRANCH=$(git -C "$CHECKOUT_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  LOCAL_BRANCH_SHA=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" 2>/dev/null || true)
}

check_clean_worktree() {
  local status staged unstaged untracked details
  status=$(git -C "$CHECKOUT_DIR" status --porcelain=v1 --untracked-files=normal)
  if [[ -z "$status" ]]; then
    return 0
  fi

  staged=$(git -C "$CHECKOUT_DIR" diff --cached --name-status)
  unstaged=$(git -C "$CHECKOUT_DIR" diff --name-status)
  untracked=$(git -C "$CHECKOUT_DIR" ls-files --others --exclude-standard)
  details=""
  if [[ -n "$staged" ]]; then
    details+=$'\n  staged changes:\n'
    details+=$(printf '%s\n' "$staged" | sed 's/^/    /')
  fi
  if [[ -n "$unstaged" ]]; then
    details+=$'\n  unstaged changes:\n'
    details+=$(printf '%s\n' "$unstaged" | sed 's/^/    /')
  fi
  if [[ -n "$untracked" ]]; then
    details+=$'\n  untracked files:\n'
    details+=$(printf '%s\n' "$untracked" | sed 's/^/    /')
  fi
  fail "$EXIT_DIRTY" "deployment checkout is not clean; refusing to update$details"
}

check_config_not_tracked() {
  if git -C "$CHECKOUT_DIR" ls-files --error-unmatch -- "$CONFIG_PATH" >/dev/null 2>&1; then
    fail "$EXIT_CONFIG_COLLISION" "$CONFIG_PATH is tracked in the current checkout; refusing to treat tracked config as deployment state"
  fi
}

config_fingerprint() {
  if [[ -f "$CHECKOUT_DIR/$CONFIG_PATH" ]]; then
    git -C "$CHECKOUT_DIR" hash-object -- "$CONFIG_PATH"
  else
    printf 'missing'
  fi
}

is_ancestor() {
  git -C "$CHECKOUT_DIR" merge-base --is-ancestor "$1" "$2" 2>/dev/null
}

fetch_target() {
  local status=0
  # Suppress transport output: it can contain the remote URL and credentials.
  git -C "$CHECKOUT_DIR" fetch --quiet --no-tags "$REMOTE" "$BRANCH" >/dev/null 2>&1 ||
    status=$?
  if (( status != 0 )); then
    fail "$EXIT_FETCH" "failed to fetch $REMOTE/$BRANCH (git fetch exited $status)"
  fi

  # Capture FETCH_HEAD immediately so a later ref write cannot change the target.
  TARGET_SHA=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet 'FETCH_HEAD^{commit}') ||
    fail "$EXIT_TARGET" "fetched $REMOTE/$BRANCH did not record a FETCH_HEAD commit"
  git -C "$CHECKOUT_DIR" cat-file -e "$TARGET_SHA^{commit}" 2>/dev/null ||
    fail "$EXIT_TARGET" "fetched commit $TARGET_SHA is not available locally"
}

check_ignored_collisions() {
  local path collisions=0
  if git -C "$CHECKOUT_DIR" cat-file -e "$TARGET_SHA:$CONFIG_PATH" 2>/dev/null; then
    fail "$EXIT_CONFIG_COLLISION" "target commit tracks $CONFIG_PATH; refusing to overwrite ignored deployment config"
  fi

  # Only target paths that the current checkout ignores and that exist locally
  # can be silently overwritten. Git's --no-overwrite-ignore remains the final
  # backstop for parent conflicts such as an ignored file replaced by a tree.
  while IFS= read -r -d '' path; do
    if [[ -e "$CHECKOUT_DIR/$path" || -L "$CHECKOUT_DIR/$path" ]]; then
      printf '[deploy-guard] ignored local path would be overwritten by target: %s\n' "$path" >&2
      collisions=1
    fi
  done < <(
    git -C "$CHECKOUT_DIR" ls-tree -r -z --name-only "$TARGET_SHA" |
      git -C "$CHECKOUT_DIR" check-ignore --stdin -z || true
  )

  (( collisions == 0 )) ||
    fail "$EXIT_CONFIG_COLLISION" "target tracks ignored local path(s); refusing to overwrite them"
}

head_reachable_from_local_branch() {
  local sha=$1 ref
  while IFS= read -r ref; do
    if is_ancestor "$sha" "$ref"; then
      return 0
    fi
  done < <(git -C "$CHECKOUT_DIR" for-each-ref --format='%(refname)' refs/heads/)
  return 1
}

validate_main_update() {
  local counts ahead behind
  if [[ -z "$LOCAL_BRANCH_SHA" ]]; then
    log "local $BRANCH is missing; it will be created at the fetched commit"
    return 0
  fi
  if [[ "$LOCAL_BRANCH_SHA" == "$TARGET_SHA" ]]; then
    return 0
  fi
  if ! is_ancestor "$LOCAL_BRANCH_SHA" "$TARGET_SHA"; then
    counts=$(git -C "$CHECKOUT_DIR" rev-list --left-right --count \
      "refs/heads/$BRANCH...$TARGET_SHA" 2>/dev/null || true)
    ahead='?'
    behind='?'
    if [[ -n "$counts" ]]; then
      read -r ahead behind <<<"$counts"
    fi
    fail "$EXIT_DIVERGED" "local $BRANCH is ahead of or diverged from $REMOTE/$BRANCH (ahead/behind: $ahead $behind); refusing destructive update"
  fi
}

validate_current_position() {
  local counts ahead behind
  if [[ -n "$CURRENT_BRANCH" ]]; then
    if [[ "$CURRENT_BRANCH" == "$BRANCH" &&
      "$CURRENT_HEAD" != "$TARGET_SHA" ]] &&
      ! is_ancestor "$CURRENT_HEAD" "$TARGET_SHA"; then
      counts=$(git -C "$CHECKOUT_DIR" rev-list --left-right --count \
        "HEAD...$TARGET_SHA" 2>/dev/null || true)
      ahead='?'
      behind='?'
      if [[ -n "$counts" ]]; then
        read -r ahead behind <<<"$counts"
      fi
      fail "$EXIT_DIVERGED" "local $BRANCH is ahead of or diverged from $REMOTE/$BRANCH (ahead/behind: $ahead $behind); refusing destructive update"
    fi
    return 0
  fi

  # Clean detached HEAD: recover when the commit is already contained in the
  # fetched target or reachable from a local branch. Otherwise the commit is
  # local-only and moving would leave it unreachable.
  if [[ "$CURRENT_HEAD" == "$TARGET_SHA" ]] || is_ancestor "$CURRENT_HEAD" "$TARGET_SHA"; then
    log "detached HEAD $CURRENT_HEAD is contained in the fetched target"
    return 0
  fi
  if head_reachable_from_local_branch "$CURRENT_HEAD"; then
    log "detached HEAD $CURRENT_HEAD is reachable from a local branch"
    return 0
  fi
  fail "$EXIT_DETACHED" "HEAD is detached at $CURRENT_HEAD, which is not reachable from any local branch or $REMOTE/$BRANCH; refusing to discard a local-only commit"
}

find_other_worktree_for_branch() {
  local line worktree="" branch="" resolved
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -z "$line" ]]; then
      if [[ "$branch" == "refs/heads/$BRANCH" && -n "$worktree" ]]; then
        resolved=$(cd -- "$worktree" 2>/dev/null && pwd -P) || resolved=$worktree
        if [[ "$resolved" != "$CHECKOUT_DIR" ]]; then
          printf '%s\n' "$resolved"
          return 0
        fi
      fi
      worktree=""
      branch=""
      continue
    fi
    case "$line" in
      worktree\ *) worktree=${line#worktree } ;;
      branch\ *) branch=${line#branch } ;;
    esac
  done < <(git -C "$CHECKOUT_DIR" worktree list --porcelain 2>/dev/null)

  if [[ "$branch" == "refs/heads/$BRANCH" && -n "$worktree" ]]; then
    resolved=$(cd -- "$worktree" 2>/dev/null && pwd -P) || resolved=$worktree
    if [[ "$resolved" != "$CHECKOUT_DIR" ]]; then
      printf '%s\n' "$resolved"
      return 0
    fi
  fi
  return 1
}

ensure_branch_not_owned_elsewhere() {
  local other other_head
  if other=$(find_other_worktree_for_branch); then
    other_head=$(git -C "$other" rev-parse --verify --quiet HEAD 2>/dev/null || true)
    rollback_local_branch || true
    restore_original_checkout || true
    fail "$EXIT_BRANCH_CHECKED_OUT" \
      "local $BRANCH is checked out in another worktree: $other (HEAD ${other_head:-unknown}); refusing to move a branch owned by another worktree"
  fi
}

move_worktree_to_target() {
  local checkout_output
  if [[ "$CURRENT_BRANCH" == "$BRANCH" && "$CURRENT_HEAD" == "$TARGET_SHA" ]]; then
    log "checkout is up-to-date at $TARGET_SHA"
    return 0
  fi

  if [[ -n "$CURRENT_BRANCH" && "$CURRENT_BRANCH" != "$BRANCH" ]]; then
    log "leaving branch $CURRENT_BRANCH for $BRANCH; its commits stay on that branch"
  elif [[ -z "$CURRENT_BRANCH" ]]; then
    log "recovering detached HEAD $CURRENT_HEAD"
  fi

  # Move straight to the fetched tree so no intermediate local-main tree can
  # overwrite ignored files. --no-overwrite-ignore makes Git abort rather than
  # clobber ignored files or hit a parent directory/file conflict.
  if ! checkout_output=$(git -C "$CHECKOUT_DIR" checkout --quiet \
    --no-overwrite-ignore --detach "$TARGET_SHA" 2>&1); then
    if [[ "$checkout_output" == *"would be overwritten"* ]]; then
      fail "$EXIT_CONFIG_COLLISION" "refusing to overwrite ignored or untracked local files while moving to $TARGET_SHA"
    fi
    fail "$EXIT_UPDATE" "could not move the working tree to $TARGET_SHA"
  fi
  WORKTREE_MOVED=1
}

rollback_local_branch() {
  if (( REF_CREATED )); then
    printf 'delete refs/heads/%s %s\n' "$BRANCH" "$TARGET_SHA" |
      git -C "$CHECKOUT_DIR" update-ref --stdin >/dev/null 2>&1 || return 1
    REF_CREATED=0
  elif (( REF_UPDATED )); then
    printf 'update refs/heads/%s %s %s\n' "$BRANCH" "$LOCAL_BRANCH_SHA" "$TARGET_SHA" |
      git -C "$CHECKOUT_DIR" update-ref --stdin >/dev/null 2>&1 || return 1
    REF_UPDATED=0
  fi
  return 0
}

restore_original_checkout() {
  if (( WORKTREE_MOVED == 0 )); then
    return 0
  fi
  git -C "$CHECKOUT_DIR" checkout --quiet --no-overwrite-ignore --detach "$CURRENT_HEAD" >/dev/null 2>&1 ||
    return 1
  if [[ -n "$CURRENT_BRANCH" ]]; then
    git -C "$CHECKOUT_DIR" symbolic-ref HEAD "refs/heads/$CURRENT_BRANCH" >/dev/null 2>&1 ||
      return 1
  fi
  WORKTREE_MOVED=0
  return 0
}

handle_ref_update_failure() {
  local current
  current=$(git -C "$CHECKOUT_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" 2>/dev/null || true)
  if ! restore_original_checkout; then
    fail "$EXIT_UPDATE" "could not update local $BRANCH to $TARGET_SHA and could not restore the original checkout"
  fi
  if [[ -z "$LOCAL_BRANCH_SHA" && -n "$current" ]] ||
    [[ -n "$LOCAL_BRANCH_SHA" && "$current" != "$LOCAL_BRANCH_SHA" ]]; then
    fail "$EXIT_REF_RACE" \
      "local $BRANCH changed while fetching (expected ${LOCAL_BRANCH_SHA:-missing}, found ${current:-missing}); refusing to overwrite it"
  fi
  fail "$EXIT_UPDATE" "could not update local $BRANCH to $TARGET_SHA"
}

sync_local_branch() {
  if [[ -z "$LOCAL_BRANCH_SHA" ]]; then
    # "create" is conditional: if another process created main while the fetch
    # ran, the transaction fails instead of overwriting that local-only ref.
    if ! printf 'create refs/heads/%s %s\n' "$BRANCH" "$TARGET_SHA" |
      git -C "$CHECKOUT_DIR" update-ref --stdin >/dev/null 2>&1; then
      handle_ref_update_failure
    fi
    REF_CREATED=1
    log "created local $BRANCH at $TARGET_SHA"
    return 0
  fi

  # The expected old value makes this fast-forward conditional: a concurrent
  # change to main fails the transaction instead of being overwritten.
  if ! printf 'update refs/heads/%s %s %s\n' "$BRANCH" "$TARGET_SHA" "$LOCAL_BRANCH_SHA" |
    git -C "$CHECKOUT_DIR" update-ref --stdin >/dev/null 2>&1; then
    handle_ref_update_failure
  fi
  REF_UPDATED=1
  if [[ "$LOCAL_BRANCH_SHA" != "$TARGET_SHA" ]]; then
    log "fast-forwarded local $BRANCH to $TARGET_SHA"
  else
    log "local $BRANCH is already at $TARGET_SHA"
  fi
}

attach_branch() {
  if ! git -C "$CHECKOUT_DIR" symbolic-ref HEAD "refs/heads/$BRANCH" >/dev/null 2>&1; then
    rollback_local_branch || true
    restore_original_checkout || true
    fail "$EXIT_UPDATE" "could not attach HEAD to $BRANCH at $TARGET_SHA"
  fi
  log "moved to $BRANCH at fetched $TARGET_SHA"
}

verify_config_state() {
  if git -C "$CHECKOUT_DIR" ls-files --error-unmatch -- "$CONFIG_PATH" >/dev/null 2>&1; then
    fail "$EXIT_CONFIG_COLLISION" "$CONFIG_PATH is tracked in the resulting checkout; refusing to deploy tracked config"
  fi
  if ! git -C "$CHECKOUT_DIR" check-ignore -q -- "$CONFIG_PATH"; then
    fail "$EXIT_CONFIG_COLLISION" "resulting checkout does not ignore $CONFIG_PATH; refusing to deploy a config file git would track"
  fi
}

verify_result() {
  local head branch
  head=$(git -C "$CHECKOUT_DIR" rev-parse HEAD)
  branch=$(git -C "$CHECKOUT_DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  [[ "$head" == "$TARGET_SHA" ]] ||
    fail "$EXIT_UPDATE" "checkout HEAD $head does not match fetched target $TARGET_SHA"
  [[ "$branch" == "$BRANCH" ]] ||
    fail "$EXIT_UPDATE" "checkout is on '${branch:-detached}' instead of '$BRANCH'"
  verify_config_state
  check_clean_worktree
}

validate_arguments "$@"
validate_checkout
resolve_state

config_before=$(config_fingerprint)
check_clean_worktree
check_config_not_tracked

fetch_target
check_ignored_collisions
validate_main_update
validate_current_position
ensure_branch_not_owned_elsewhere
move_worktree_to_target
ensure_branch_not_owned_elsewhere
sync_local_branch
ensure_branch_not_owned_elsewhere
attach_branch
verify_result

config_after=$(config_fingerprint)
[[ "$config_before" == "$config_after" ]] ||
  fail "$EXIT_CONFIG_CHANGED" "$CONFIG_PATH changed during checkout update"

log "deployment checkout guard passed: $BRANCH at $TARGET_SHA"
