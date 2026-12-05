#!/usr/bin/env bash
# Contract checks for the production workflow. Run from any checkout of the repo.
set -euo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORKFLOW=${WORKFLOW:-"$TEST_DIR/../../workflows/deploy.yml"}

python3 - "$WORKFLOW" <<'PY'
import sys
import yaml

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    workflow = yaml.safe_load(handle)

assert isinstance(workflow, dict), "workflow must be a mapping"

# PyYAML implements YAML 1.1, so the bare key on is parsed as True.
triggers = workflow.get("on", workflow.get(True))
assert isinstance(triggers, dict), "workflow must define triggers"
assert set(triggers) == {"push"}, f"only push may trigger deploys, got {sorted(triggers)}"
assert triggers["push"]["branches"] == ["main"], "deploys must only run for main"

concurrency = workflow.get("concurrency")
assert isinstance(concurrency, dict), "production deploys must be serialized"
assert isinstance(concurrency.get("group"), str) and concurrency["group"], "concurrency group is required"
assert concurrency.get("cancel-in-progress") is False, "in-flight deploys must not be cancelled"

assert workflow.get("permissions", {}).get("contents") == "read"

job = workflow["jobs"]["deploy"]
assert job["runs-on"] == "ubuntu-latest"
steps = job["steps"]
names = [step.get("name") for step in steps]
for required in (
    "Check out deployment guard",
    "Configure SSH",
    "Update deployment checkout",
    "Create production environment file",
    "Upload production environment file",
    "Deploy to OCI",
):
    assert required in names, f"missing workflow step: {required}"

guard_index = names.index("Update deployment checkout")
upload_index = names.index("Upload production environment file")
deploy_index = names.index("Deploy to OCI")
assert guard_index < upload_index, "the guard must run before the .env.production upload"
assert upload_index < deploy_index, "the .env.production upload must run before compose"
assert guard_index < names.index("Create production environment file"), \
    "the guard must run before the environment file is prepared"
assert names[guard_index + 1:] == [
    "Create production environment file",
    "Upload production environment file",
    "Deploy to OCI",
], "only env creation, upload, and compose may follow the guard"

for step in steps:
    assert step.get("continue-on-error") is not True, f"step must fail the job: {step.get('name')}"
    assert "if" not in step, f"step must be skipped on earlier failure: {step.get('name')}"

guard_step = next(step for step in steps if step.get("name") == "Update deployment checkout")
guard_run = guard_step["run"]
assert ".github/scripts/oci-deploy-checkout-guard.sh" in guard_run
assert "/home/ubuntu/WhatToEat" in guard_run
assert "bash -s --" in guard_run
assert "set -euo pipefail" in guard_run, "guard step must fail the job on a non-zero SSH exit"
assert "|| true" not in guard_run, "guard failures must not be masked"
assert "if" not in job, "the deploy job must not be conditional"

upload_step = next(step for step in steps if step.get("name") == "Upload production environment file")
upload_run = upload_step["run"]
assert "scp " in upload_run
assert ".env.production" in upload_run
assert "/home/ubuntu/WhatToEat/.env.production" in upload_run

deploy_step = next(step for step in steps if step.get("name") == "Deploy to OCI")
deploy_run = deploy_step["run"]
assert "docker compose --env-file .env.production up -d --build" in deploy_run
assert "backend is healthy" in deploy_run
assert "exit 1" in deploy_run
assert "git pull" not in deploy_run, "deployment must use the guarded exact commit"

checkout_step = next(step for step in steps if step.get("name") == "Check out deployment guard")
assert checkout_step["uses"] == "actions/checkout@v4"
assert checkout_step["with"]["persist-credentials"] is False

print("deploy workflow contract ok")
PY
