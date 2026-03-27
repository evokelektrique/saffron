#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="deploy"
PROFILE="host"
BOOTSTRAP_URI=""
FORCE="false"
SKIP_BUILD="false"
OPERATOR_BIN="${SERVER_DIR}/_build/prod/rel/saffron_server/bin/saffron-operator"

usage() {
  cat <<EOF
usage:
  ./scripts/setup_gateway.sh [OUT_DIR] [--profile host|docker] [--bootstrap-uri URI] [--force] [--skip-build]

examples:
  ./scripts/setup_gateway.sh
  ./scripts/setup_gateway.sh deploy --bootstrap-uri 'saffron://...'
  ./scripts/setup_gateway.sh /tmp/saffron-deploy --profile docker --force
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)
      PROFILE="${2:-}"
      shift 2
      ;;
    --bootstrap-uri)
      BOOTSTRAP_URI="${2:-}"
      shift 2
      ;;
    --force)
      FORCE="true"
      shift
      ;;
    --skip-build)
      SKIP_BUILD="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      OUT_DIR="$1"
      shift
      ;;
  esac
done

if [[ "${PROFILE}" != "host" && "${PROFILE}" != "docker" ]]; then
  echo "--profile must be host or docker" >&2
  exit 1
fi

cd "${SERVER_DIR}"

if [[ "${SKIP_BUILD}" != "true" || ! -x "${OPERATOR_BIN}" ]]; then
  echo "Building production release in ${SERVER_DIR}"
  MIX_ENV=prod mix release --overwrite
fi

CMD=("${OPERATOR_BIN}" "setup" "init" "--out-dir" "${OUT_DIR}" "--profile" "${PROFILE}")

if [[ -n "${BOOTSTRAP_URI}" ]]; then
  CMD+=("--bootstrap-uri" "${BOOTSTRAP_URI}")
fi

if [[ "${FORCE}" == "true" ]]; then
  CMD+=("--force")
fi

echo "Running interactive gateway setup with output under ${OUT_DIR}"
"${CMD[@]}"

cat <<EOF

Setup finished.

Key paths:
  config: ${OUT_DIR}/config/deployment.yml
  env: ${OUT_DIR}/env/
  bootstrap: ${OUT_DIR}/bootstrap/bootstrap.json
  secrets: ${OUT_DIR}/generated/secrets/

Next steps:
  1. Review the generated env and deployment files.
  2. For Docker Compose, use ${OUT_DIR}/env/*.env and ${OUT_DIR}/bootstrap/bootstrap.json.
  3. For host installs, point systemd EnvironmentFile entries at ${OUT_DIR}/env/*.env.
EOF
