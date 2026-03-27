#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
INSTALL_DIR="${1:-/opt/saffron}"
RELEASE_DIR="${SERVER_DIR}/_build/prod/rel/saffron_server"

echo "Building Saffron release in ${SERVER_DIR}"
cd "${SERVER_DIR}"
MIX_ENV=prod mix deps.get
MIX_ENV=prod mix compile
MIX_ENV=prod mix release

echo "Installing release to ${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
cp -R "${RELEASE_DIR}/." "${INSTALL_DIR}/"

mkdir -p "${INSTALL_DIR}/deploy/env" "${INSTALL_DIR}/deploy/systemd" "${INSTALL_DIR}/deploy/yaml" "${INSTALL_DIR}/bootstrap"
cp -n "${SERVER_DIR}"/deploy/env/*.example "${INSTALL_DIR}/deploy/env/" || true
cp -n "${SERVER_DIR}"/deploy/systemd/*.example "${INSTALL_DIR}/deploy/systemd/" || true
cp -n "${SERVER_DIR}"/deploy/yaml/*.yml "${INSTALL_DIR}/deploy/yaml/" || true
cp -n "${SERVER_DIR}/examples/config/production_fronted_template.exs" "${INSTALL_DIR}/deploy/" || true

cat <<EOF

Saffron release installed to:
  ${INSTALL_DIR}

Next steps:
  1. Fast interactive path:
     ${INSTALL_DIR}/bin/saffron-operator setup init --out-dir ${INSTALL_DIR}/deploy
  2. Manual YAML path:
     edit ${INSTALL_DIR}/deploy/yaml/production-three-role.example.yml
     then use ${INSTALL_DIR}/bin/saffron-operator secret/bootstrap/config commands
  3. Use the systemd example in:
     ${INSTALL_DIR}/deploy/systemd/saffron-server.service.example
     or run the release directly:
     ${INSTALL_DIR}/bin/saffron_server foreground

The deployment tutorial is in:
  ${SERVER_DIR}/docs/deployment-tutorial.md

EOF
