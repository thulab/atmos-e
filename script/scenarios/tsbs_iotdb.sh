#!/usr/bin/env bash

# Run the TSBS IoTDB scenario selected by atmos.sh through the shared lifecycle.
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi
if shopt -oq posix; then
    exec bash "${BASH_SOURCE[0]}" "$@"
fi

set -u
set -o pipefail

SCENARIO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCENARIO_DIR}/../modules/scenarios/tsbs_iotdb.sh"
source "${SCENARIO_DIR}/../framework/runner.sh"
run_scenario "$@"
