#!/usr/bin/env bash
# Safe deployment entrypoint for the hand-run CodeGraph hub Compose stack.
#
# The containers are plain `docker compose` services under
# /opt/codegraph-hub. Do not hand this stack to Dokploy's source deploy:
# it would create a second Compose project with the same service and
# container names.
set -euo pipefail

CODEGRAPH_HOME="${CODEGRAPH_HOME:-/opt/codegraph-hub}"
COMPOSE_FILE="${CODEGRAPH_COMPOSE_FILE:-${CODEGRAPH_HOME}/deploy/docker/docker-compose.yml}"
LOCK_FILE="${CODEGRAPH_DEPLOY_LOCK:-/var/lock/codegraph-deploy.lock}"
FORCE_DEPLOY="${FORCE_DEPLOY:-0}"

if [[ ! -d "${CODEGRAPH_HOME}/.git" ]]; then
  echo "CodeGraph checkout not found at ${CODEGRAPH_HOME}" >&2
  exit 2
fi
if [[ ! -f "${COMPOSE_FILE}" ]]; then
  echo "Compose file not found at ${COMPOSE_FILE}" >&2
  exit 2
fi

# Prevent overlapping deploys from concurrent runs or retries.
exec 9>"${LOCK_FILE}"
if ! flock -n 9; then
  echo "Another CodeGraph deploy is already running" >&2
  exit 69
fi

cd "${CODEGRAPH_HOME}"

# Runtime configuration and indexed repo data must stay untracked/ignored.
for path in deploy/docker/.env deploy/docker/repos.txt deploy/docker/ts-state; do
  if [[ -e "${path}" ]] && ! git check-ignore -q -- "${path}"; then
    echo "Refusing to deploy: ${path} exists but is not ignored" >&2
    exit 4
  fi
done

# Never discard local tracked edits automatically.
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "Refusing to deploy: tracked files have local changes" >&2
  git status --short --untracked-files=no >&2
  exit 4
fi

before=$(git rev-parse --verify HEAD)
git fetch --quiet origin main
remote=$(git rev-parse --verify origin/main)

if [[ "${before}" == "${remote}" && "${FORCE_DEPLOY}" != "1" ]]; then
  echo "CodeGraph already at ${remote}; no deployment needed"
  exit 0
fi

# The checkout is the deployment source of truth. Untracked runtime files
# (repos.txt, ts-state, ignored .env) are preserved by reset --hard.
git reset --hard --quiet "${remote}"

compose_dir=$(dirname "${COMPOSE_FILE}")
(
  cd "${compose_dir}"
  docker compose -f "${COMPOSE_FILE}" up -d --build --remove-orphans
)

# Verify the service rather than assuming `codegraph status` reports revision data.
if ! docker inspect --format '{{.State.Running}}' codegraph-mcp 2>/dev/null | grep -qx 'true'; then
  echo "codegraph-mcp did not stay running after deployment" >&2
  docker compose -f "${COMPOSE_FILE}" ps >&2
  exit 5
fi

mkdir -p /var/log
printf 'deployed at %s from %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "${remote}" \
  >> /var/log/codegraph-deploy.log

echo "CodeGraph deployed: ${before} -> ${remote}"
exit 0
