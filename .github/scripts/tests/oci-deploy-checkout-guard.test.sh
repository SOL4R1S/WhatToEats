#!/usr/bin/env bash
# Disposable-repository tests for the OCI deployment checkout guard.
set -uo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GUARD=${GUARD:-"$TEST_DIR/../oci-deploy-checkout-guard.sh"}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
FAILED=()
TEST_FAILED=0
GUARD_STATUS=0
GUARD_OUTPUT=""

note() {
  printf '  %s\n' "$*"
}

fail_assert() {
  TEST_FAILED=1
  printf '  ASSERTION FAILED: %s\n' "$*"
}

assert_status() {
  if [[ "$GUARD_STATUS" != "$1" ]]; then
    fail_assert "expected guard exit $1, got $GUARD_STATUS"
  fi
}

assert_eq() {
  if [[ "$1" != "$2" ]]; then
    fail_assert "expected [$1], got [$2]"
  fi
}

assert_output_contains() {
  if [[ "$GUARD_OUTPUT" != *"$1"* ]]; then
    fail_assert "guard output did not contain [$1]"
  fi
}

assert_output_not_contains() {
  if [[ "$GUARD_OUTPUT" == *"$1"* ]]; then
    fail_assert "guard output leaked [$1]"
  fi
}

assert_file_contains() {
  if ! grep -Fq -- "$2" "$1"; then
    fail_assert "$1 did not contain [$2]"
  fi
}

assert_clean() {
  local status
  status=$(git -C "$1/deploy" status --porcelain=v1 --untracked-files=normal)
  if [[ -n "$status" ]]; then
    fail_assert "expected clean status, got: $status"
  fi
}

assert_ignored_untracked() {
  local base=$1 path=$2
  if ! git -C "$base/deploy" check-ignore -q -- "$path"; then
    fail_assert "$path is not ignored in the resulting checkout"
  fi
  if git -C "$base/deploy" ls-files --error-unmatch -- "$path" >/dev/null 2>&1; then
    fail_assert "$path is tracked in the resulting checkout"
  fi
}

new_repo() {
  local name=$1
  local base="$WORK/$name"
  mkdir -p "$base"

  git init --bare -q --initial-branch=main "$base/remote.git"
  git init -q --initial-branch=main "$base/seed"
  git -C "$base/seed" remote add origin "$base/remote.git"
  git -C "$base/seed" config user.name "Guard Test"
  git -C "$base/seed" config user.email "guard-test@example.com"
  printf 'version 1\n' > "$base/seed/app.txt"
  if (( $# >= 2 )); then
    printf '%s' "$2" > "$base/seed/.gitignore"
  else
    printf '/.env.production\n' > "$base/seed/.gitignore"
  fi
  git -C "$base/seed" add app.txt .gitignore
  git -C "$base/seed" commit -q -m "initial"
  git -C "$base/seed" push -q origin main

  git clone -q "$base/remote.git" "$base/deploy"
  git -C "$base/deploy" config user.name "Guard Test"
  git -C "$base/deploy" config user.email "guard-test@example.com"
  printf '%s\n' "$base"
}

advance_remote() {
  local base=$1
  local content=$2
  printf '%s\n' "$content" >> "$base/seed/app.txt"
  git -C "$base/seed" add app.txt
  git -C "$base/seed" commit -q -m "remote $content"
  git -C "$base/seed" push -q origin main
}

remote_head() {
  git -C "$1/remote.git" rev-parse refs/heads/main
}

local_head() {
  git -C "$1/deploy" rev-parse HEAD
}

run_guard() {
  local base=$1
  if GUARD_OUTPUT=$("$GUARD" "$base/deploy" 2>&1); then
    GUARD_STATUS=0
  else
    GUARD_STATUS=$?
  fi
}

test_up_to_date() {
  local base before
  base=$(new_repo up_to_date)
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "up-to-date"
  assert_clean "$base"
}

test_stdin_invocation_used_by_workflow() {
  local base target
  base=$(new_repo stdin_invocation)
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")

  if GUARD_OUTPUT=$(bash -s -- "$base/deploy" < "$GUARD" 2>&1); then
    GUARD_STATUS=0
  else
    GUARD_STATUS=$?
  fi

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
}

test_fast_forward_to_exact_fetched_commit() {
  local base target
  base=$(new_repo fast_forward)
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
  assert_eq "$(git -C "$base/deploy" rev-parse refs/remotes/origin/main)" "$target"
  assert_file_contains "$base/deploy/app.txt" "version 2"
  assert_output_contains "moved to main"
  assert_ignored_untracked "$base" ".env.production"
  assert_clean "$base"
}

test_feature_branch_switches_safely() {
  local base target
  base=$(new_repo feature_branch)
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")
  git -C "$base/deploy" switch -q -c feature/work

  run_guard "$base"

  assert_status 0
  assert_eq "$(git -C "$base/deploy" symbolic-ref --short HEAD)" "main"
  assert_eq "$(local_head "$base")" "$target"
  assert_clean "$base"
}

test_missing_local_main_is_created() {
  local base target old
  base=$(new_repo missing_local_main)
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")
  old=$(local_head "$base")
  git -C "$base/deploy" branch -m main old-main

  run_guard "$base"

  assert_status 0
  assert_eq "$(git -C "$base/deploy" symbolic-ref --short HEAD)" "main"
  assert_eq "$(local_head "$base")" "$target"
  if ! git -C "$base/deploy" show-ref --verify --quiet refs/heads/main; then
    fail_assert "local main branch was not created"
  fi
  assert_eq "$(git -C "$base/deploy" rev-parse refs/heads/old-main)" "$old"
}

test_missing_remote_main_fails() {
  local base before
  base=$(new_repo missing_remote_main)
  git -C "$base/remote.git" branch -m main trunk
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 12
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "failed to fetch"
}

test_staged_changes_are_rejected() {
  local base before
  base=$(new_repo dirty_staged)
  printf 'staged change\n' >> "$base/deploy/app.txt"
  git -C "$base/deploy" add app.txt
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 11
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "staged"
  if git -C "$base/deploy" diff --cached --quiet; then
    fail_assert "staged change was discarded"
  fi
}

test_unstaged_changes_are_rejected() {
  local base before
  base=$(new_repo dirty_unstaged)
  printf 'unstaged change\n' >> "$base/deploy/app.txt"
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 11
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "unstaged"
  if git -C "$base/deploy" diff --quiet; then
    fail_assert "unstaged change was discarded"
  fi
}

test_untracked_files_are_rejected() {
  local base before
  base=$(new_repo dirty_untracked)
  printf 'notes\n' > "$base/deploy/notes.txt"
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 11
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "untracked"
  if [[ ! -f "$base/deploy/notes.txt" ]]; then
    fail_assert "untracked file was removed"
  fi
}

test_ignored_config_survives_fast_forward() {
  local base target before_hash after_hash
  base=$(new_repo ignored_config)
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")
  printf 'SECRET=production\n' > "$base/deploy/.env.production"
  before_hash=$(git -C "$base/deploy" hash-object -- .env.production)

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
  after_hash=$(git -C "$base/deploy" hash-object -- .env.production)
  assert_eq "$after_hash" "$before_hash"
  assert_ignored_untracked "$base" ".env.production"
  assert_clean "$base"
}

test_ignored_file_collision_is_rejected() {
  local base before
  base=$(new_repo ignored_collision)
  printf 'REMOTE=1\n' > "$base/seed/.env.production"
  git -C "$base/seed" add -f .env.production
  git -C "$base/seed" commit -q -m "track production env"
  git -C "$base/seed" push -q origin main
  printf 'LOCAL=1\n' > "$base/deploy/.env.production"
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 17
  assert_eq "$(local_head "$base")" "$before"
  assert_file_contains "$base/deploy/.env.production" "LOCAL=1"
  assert_output_contains "ignored"
}

test_ahead_main_is_rejected() {
  local base before
  base=$(new_repo ahead)
  printf 'local only\n' >> "$base/deploy/app.txt"
  git -C "$base/deploy" commit -q -am "local only"
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 16
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "ahead of or diverged"
}

test_diverged_main_is_rejected() {
  local base before
  base=$(new_repo diverged)
  advance_remote "$base" "version 2"
  printf 'local only\n' >> "$base/deploy/app.txt"
  git -C "$base/deploy" commit -q -am "local only"
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 16
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "diverged"
}

test_fetch_failure_with_stale_tracking_ref() {
  local base before stale
  base=$(new_repo fetch_failure_stale)
  stale=$(git -C "$base/deploy" rev-parse refs/remotes/origin/main)
  advance_remote "$base" "version 2"
  before=$(local_head "$base")
  git -C "$base/deploy" remote set-url origin "http://127.0.0.1:9/missing.git"

  run_guard "$base"

  assert_status 12
  assert_eq "$(local_head "$base")" "$before"
  assert_output_contains "failed to fetch"
  assert_output_contains "target has not been fetched"
  assert_eq "$(git -C "$base/deploy" rev-parse refs/remotes/origin/main)" "$stale"
}

test_detached_head_unreachable_is_rejected() {
  local base detached
  base=$(new_repo detached_unreachable)
  git -C "$base/deploy" checkout -q --detach HEAD
  printf 'local only\n' > "$base/deploy/local.txt"
  git -C "$base/deploy" add local.txt
  git -C "$base/deploy" commit -q -m "detached local only"
  detached=$(local_head "$base")
  advance_remote "$base" "version 2"

  run_guard "$base"

  assert_status 14
  assert_eq "$(local_head "$base")" "$detached"
  git -C "$base/deploy" cat-file -e "$detached^{commit}" ||
    fail_assert "detached local commit was lost"
  assert_output_contains "detached"
  assert_output_contains "current branch: (detached)"
  assert_output_contains "current head: $detached"
}

test_detached_head_reachable_from_branch_recovers() {
  local base target feature
  base=$(new_repo detached_reachable)
  git -C "$base/deploy" switch -q -c feature/detached
  printf 'feature\n' > "$base/deploy/feature.txt"
  git -C "$base/deploy" add feature.txt
  git -C "$base/deploy" commit -q -m "feature commit"
  feature=$(local_head "$base")
  git -C "$base/deploy" checkout -q --detach "$feature"
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(git -C "$base/deploy" symbolic-ref --short HEAD)" "main"
  assert_eq "$(local_head "$base")" "$target"
  assert_eq "$(git -C "$base/deploy" rev-parse refs/heads/feature/detached)" "$feature"
  assert_clean "$base"
}

test_feature_branch_commits_are_preserved() {
  local base target feature
  base=$(new_repo feature_commits)
  git -C "$base/deploy" switch -q -c feature/own
  printf 'work\n' > "$base/deploy/work.txt"
  git -C "$base/deploy" add work.txt
  git -C "$base/deploy" commit -q -m "feature work"
  feature=$(local_head "$base")
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(git -C "$base/deploy" symbolic-ref --short HEAD)" "main"
  assert_eq "$(local_head "$base")" "$target"
  assert_eq "$(git -C "$base/deploy" rev-parse refs/heads/feature/own)" "$feature"
  assert_eq "$(git -C "$base/deploy" show feature/own:work.txt)" "work"
  assert_clean "$base"
}

test_config_ignored_only_in_target() {
  local base target
  base=$(new_repo config_ignore_target_only "")
  printf '/.env.production\n' > "$base/seed/.gitignore"
  git -C "$base/seed" add .gitignore
  git -C "$base/seed" commit -q -m "ignore production env"
  git -C "$base/seed" push -q origin main
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
  assert_ignored_untracked "$base" ".env.production"
  assert_clean "$base"
}

test_intermediate_tracked_ignored_path_is_preserved() {
  local base old target
  base=$(new_repo intermediate_tracked_ignored $'/.env.production\ndata/\n')
  mkdir -p "$base/seed/data"
  printf 'old-tracked\n' > "$base/seed/data/store.bin"
  git -C "$base/seed" add -f data/store.bin
  git -C "$base/seed" commit -q -m "track ignored data file"
  git -C "$base/seed" push -q origin main
  old=$(remote_head "$base")
  git -C "$base/deploy" fetch -q origin
  git -C "$base/deploy" reset -q --hard "$old"

  git -C "$base/deploy" switch -q -c feature/untrack
  git -C "$base/deploy" rm -q --cached data/store.bin
  git -C "$base/deploy" commit -q -m "feature untracks data"
  printf 'local-ignored\n' > "$base/deploy/data/store.bin"

  git -C "$base/seed" rm -q --cached data/store.bin
  rm -f "$base/seed/data/store.bin"
  git -C "$base/seed" commit -q -m "remote removes tracked data"
  git -C "$base/seed" push -q origin main
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
  assert_eq "$(git -C "$base/deploy" symbolic-ref --short HEAD)" "main"
  assert_eq "$(cat "$base/deploy/data/store.bin")" "local-ignored"
  assert_eq "$(git -C "$base/deploy" rev-parse refs/heads/main)" "$target"
  assert_clean "$base"
}

test_ignored_directory_is_preserved() {
  local base target
  base=$(new_repo ignored_directory $'/.env.production\ncache/\n')
  mkdir -p "$base/deploy/cache"
  printf 'local-blob\n' > "$base/deploy/cache/blob"
  mkdir -p "$base/seed/cache"
  printf 'keep\n' > "$base/seed/cache/keep.txt"
  git -C "$base/seed" add -f cache/keep.txt
  git -C "$base/seed" commit -q -m "add tracked file in ignored dir"
  git -C "$base/seed" push -q origin main
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 0
  assert_eq "$(local_head "$base")" "$target"
  assert_eq "$(cat "$base/deploy/cache/blob")" "local-blob"
  assert_eq "$(cat "$base/deploy/cache/keep.txt")" "keep"
  assert_clean "$base"
}

test_final_ignored_collision_is_rejected() {
  local base before
  base=$(new_repo final_collision $'/.env.production\ndata/\n')
  mkdir -p "$base/deploy/data"
  printf 'LOCAL\n' > "$base/deploy/data/store.bin"
  mkdir -p "$base/seed/data"
  printf 'REMOTE\n' > "$base/seed/data/store.bin"
  git -C "$base/seed" add -f data/store.bin
  git -C "$base/seed" commit -q -m "track data file"
  git -C "$base/seed" push -q origin main
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 17
  assert_eq "$(local_head "$base")" "$before"
  assert_eq "$(cat "$base/deploy/data/store.bin")" "LOCAL"
  assert_output_contains "ignored"
}

test_parent_conflict_is_rejected() {
  local base before
  base=$(new_repo parent_conflict $'/.env.production\nmedia\n')
  printf 'LOCALFILE\n' > "$base/deploy/media"
  mkdir -p "$base/seed/media"
  printf 'tracked\n' > "$base/seed/media/inner.txt"
  git -C "$base/seed" add -f media/inner.txt
  git -C "$base/seed" commit -q -m "add media tree"
  git -C "$base/seed" push -q origin main
  before=$(local_head "$base")

  run_guard "$base"

  assert_status 17
  assert_eq "$(local_head "$base")" "$before"
  assert_eq "$(cat "$base/deploy/media")" "LOCALFILE"
  assert_output_contains "overwrite"
}

test_diverged_main_on_feature_diagnostics() {
  local base target main_sha feature_sha
  base=$(new_repo divergent_feature)
  printf 'main work\n' > "$base/deploy/main.txt"
  git -C "$base/deploy" add main.txt
  git -C "$base/deploy" commit -q -m "local main work"
  main_sha=$(git -C "$base/deploy" rev-parse refs/heads/main)
  git -C "$base/deploy" switch -q -c feature/diverged
  printf 'feature work\n' > "$base/deploy/feature.txt"
  git -C "$base/deploy" add feature.txt
  git -C "$base/deploy" commit -q -m "feature work"
  feature_sha=$(local_head "$base")
  advance_remote "$base" "version 2"
  target=$(remote_head "$base")

  run_guard "$base"

  assert_status 16
  assert_eq "$(local_head "$base")" "$feature_sha"
  assert_output_contains "current branch: feature/diverged"
  assert_output_contains "current head: $feature_sha"
  assert_output_contains "local main: $main_sha"
  assert_output_contains "local main vs target (ahead/behind): 1 1"
  assert_output_contains "target: $target"
}

test_dirty_output_does_not_leak_remote_or_subject() {
  local base
  base=$(new_repo leak_dirty)
  git -C "$base/deploy" commit -q --allow-empty -m "SECRET-COMMIT-SUBJECT-MARKER"
  git -C "$base/deploy" remote set-url origin "http://127.0.0.1:9/REPO-REMOTE-MARKER.git"
  printf 'dirty\n' >> "$base/deploy/app.txt"

  run_guard "$base"

  assert_status 11
  assert_output_contains "unstaged"
  assert_output_not_contains "REPO-REMOTE-MARKER"
  assert_output_not_contains "127.0.0.1"
  assert_output_not_contains "SECRET-COMMIT-SUBJECT-MARKER"
}

test_fetch_failure_output_does_not_leak_remote() {
  local base
  base=$(new_repo leak_fetch)
  git -C "$base/deploy" remote set-url origin "http://127.0.0.1:9/REPO-FETCH-MARKER.git?token=CREDENTIAL-MARKER"

  run_guard "$base"

  assert_status 12
  assert_output_contains "failed to fetch"
  assert_output_not_contains "REPO-FETCH-MARKER"
  assert_output_not_contains "127.0.0.1"
  assert_output_not_contains "CREDENTIAL-MARKER"
}

run_test() {
  local name=$1
  TEST_FAILED=0
  printf '== %s\n' "$name"
  "$name"
  if (( TEST_FAILED == 0 )); then
    PASS=$((PASS + 1))
    printf 'PASS %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    FAILED+=("$name")
    printf 'FAIL %s\n' "$name"
  fi
}

if [[ ! -x "$GUARD" ]]; then
  printf 'guard is missing or not executable: %s\n' "$GUARD"
fi

run_test test_up_to_date
run_test test_stdin_invocation_used_by_workflow
run_test test_fast_forward_to_exact_fetched_commit
run_test test_feature_branch_switches_safely
run_test test_missing_local_main_is_created
run_test test_missing_remote_main_fails
run_test test_staged_changes_are_rejected
run_test test_unstaged_changes_are_rejected
run_test test_untracked_files_are_rejected
run_test test_ignored_config_survives_fast_forward
run_test test_ignored_file_collision_is_rejected
run_test test_ahead_main_is_rejected
run_test test_diverged_main_is_rejected
run_test test_fetch_failure_with_stale_tracking_ref
run_test test_detached_head_unreachable_is_rejected
run_test test_detached_head_reachable_from_branch_recovers
run_test test_feature_branch_commits_are_preserved
run_test test_config_ignored_only_in_target
run_test test_intermediate_tracked_ignored_path_is_preserved
run_test test_ignored_directory_is_preserved
run_test test_final_ignored_collision_is_rejected
run_test test_parent_conflict_is_rejected
run_test test_diverged_main_on_feature_diagnostics
run_test test_dirty_output_does_not_leak_remote_or_subject
run_test test_fetch_failure_output_does_not_leak_remote

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed tests:\n'
  printf '  %s\n' "${FAILED[@]}"
  exit 1
fi
