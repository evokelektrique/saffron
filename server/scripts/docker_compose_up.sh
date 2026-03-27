#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE="${SERVER_DIR}/deploy/docker-compose.production.yml"
SETUP_SCRIPT="${SERVER_DIR}/scripts/setup_gateway.sh"
DEPLOY_DIR="deploy"
BOOTSTRAP_URI=""
FORCE="false"
FOLLOW="false"
TIMEOUT_SECONDS="90"

usage() {
  cat <<EOF
usage:
  ./scripts/docker_compose_up.sh [--bootstrap-uri URI] [--force] [--follow] [--timeout SECONDS]

This script:
  1. runs the interactive setup wizard in docker mode against ./deploy
  2. starts docker compose for the production topology
  3. waits for the owner log to emit client_config_uri=saffron://...

examples:
  ./scripts/docker_compose_up.sh
  ./scripts/docker_compose_up.sh --bootstrap-uri 'saffron://...'
  ./scripts/docker_compose_up.sh --force --follow
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bootstrap-uri)
      BOOTSTRAP_URI="${2:-}"
      shift 2
      ;;
    --force)
      FORCE="true"
      shift
      ;;
    --follow)
      FOLLOW="true"
      shift
      ;;
    --timeout)
      TIMEOUT_SECONDS="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! [[ "${TIMEOUT_SECONDS}" =~ ^[0-9]+$ ]] || [[ "${TIMEOUT_SECONDS}" -le 0 ]]; then
  echo "--timeout must be a positive integer number of seconds" >&2
  exit 1
fi

cd "${SERVER_DIR}"

SETUP_CMD=("${SETUP_SCRIPT}" "${DEPLOY_DIR}" "--profile" "docker")

if [[ -n "${BOOTSTRAP_URI}" ]]; then
  SETUP_CMD+=("--bootstrap-uri" "${BOOTSTRAP_URI}")
fi

if [[ "${FORCE}" == "true" ]]; then
  SETUP_CMD+=("--force")
fi

echo "Preparing docker deployment artifacts under ${DEPLOY_DIR}"
"${SETUP_CMD[@]}"

echo "Starting docker compose topology"
docker compose -f "${COMPOSE_FILE}" up --build -d

echo "Waiting for owner log to emit client_config_uri"
CLIENT_URI=""

for ((i = 0; i < TIMEOUT_SECONDS; i++)); do
  CLIENT_URI="$(
    docker compose -f "${COMPOSE_FILE}" logs --no-color owner 2>&1 \
      | sed -n 's/.*client_config_uri=\(saffron:\/\/[^[:space:]]*\).*/\1/p' \
      | tail -n 1
  )"

  if [[ -n "${CLIENT_URI}" ]]; then
    break
  fi

  sleep 1
done

if [[ -z "${CLIENT_URI}" ]]; then
  echo "owner started, but no client_config_uri was observed within ${TIMEOUT_SECONDS}s" >&2
  echo "inspect logs with: docker compose -f ${COMPOSE_FILE} logs owner" >&2
  exit 1
fi

cat <<EOF

Docker topology is up.

Client import URI:
  ${CLIENT_URI}

Useful commands:
  docker compose -f ${COMPOSE_FILE} ps
  docker compose -f ${COMPOSE_FILE} logs owner
  docker compose -f ${COMPOSE_FILE} down
EOF

if [[ "${FOLLOW}" == "true" ]]; then
  exec docker compose -f "${COMPOSE_FILE}" logs -f
fi
