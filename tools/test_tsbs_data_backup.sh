#!/usr/bin/env bash
# Exercise the historical-backup lifecycle with a tiny on-disk IoTDB fixture.
set -eu -o pipefail

module="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/script/modules/scenarios/tsbs_iotdb.sh"
(
    unset TSBS_DATA_BACKUP_ROOT TSBS_DEVOPS_DATA_BACKUP_DIR TSBS_IOT_DATA_BACKUP_DIR
    source "${module}"
    tsbs_backup_creation_allowed "${TSBS_DEVOPS_DATA_BACKUP_DIR}"
    tsbs_backup_creation_allowed "${TSBS_IOT_DATA_BACKUP_DIR}"
    if tsbs_backup_creation_allowed "${TSBS_DATA_BACKUP_ROOT}-other/devops"; then exit 1; fi
)

fixture="$(mktemp -d)"
trap 'rm -rf -- "${fixture}"' EXIT
TSBS_DATA_BACKUP_ROOT="${fixture}/nas/data_bk"
TSBS_DEVOPS_DATA_BACKUP_DIR="${TSBS_DATA_BACKUP_ROOT}/devops"
TSBS_IOT_DATA_BACKUP_DIR="${TSBS_DATA_BACKUP_ROOT}/iot"
TEST_INIT_PATH="${fixture}/test"
source "${module}"
instance_stage_dir="${TEST_INIT_PATH}/instance"
instance_dir="${instance_stage_dir}"
result_dir="${fixture}/results"
mkdir -p "${instance_dir}/data" "${result_dir}"

# Only the process lifecycle, privilege boundary and MySQL writer are substituted.
stop_tsbs_iotdb() { :; }
iotdb_start() { return "${restart_status:-0}"; }
persist_phase_result() {
    printf '%s|%s|%s|%s\n' "${result_phase}" "${result_status}" "${result_exit_code}" "${result_remark}" >> "${fixture}/rows"
}
sudo() { "$@"; }

USE_CASE=devops
result_phase=write
result_status=done
echo loaded > "${instance_dir}/data/marker"
restore_tsbs_historical_data
grep -qx loaded "${TSBS_DEVOPS_DATA_BACKUP_DIR}/marker"
grep -Fqx "restore_data|done|0|created historical TSBS data backup from the current load at ${TSBS_DEVOPS_DATA_BACKUP_DIR}" "${fixture}/rows"

echo fresh > "${instance_dir}/data/marker"
restore_tsbs_historical_data
grep -qx loaded "${instance_dir}/data/marker"
grep -Fqx "restore_data|done|0|restored historical TSBS data from ${TSBS_DEVOPS_DATA_BACKUP_DIR}" "${fixture}/rows"

USE_CASE=iot
mkdir -p "${TSBS_IOT_DATA_BACKUP_DIR}"
(
    sudo() {
        if [ "$1" = cp ]; then
            echo incomplete > "${5%/}/partial-file"
            return 1
        fi
        "$@"
    }
    if restore_tsbs_historical_data; then exit 1; else on_case_failure "$?"; fi
    grep -Fqx "restore_data|failed|1|failed to save loaded TSBS data to ${TSBS_IOT_DATA_BACKUP_DIR}" "${fixture}/rows"
    [ -z "$(find "${TSBS_IOT_DATA_BACKUP_DIR}" -mindepth 1 -print -quit)" ]
)
restore_tsbs_historical_data
grep -qx loaded "${TSBS_IOT_DATA_BACKUP_DIR}/marker"

restart_status=9
if restore_tsbs_historical_data; then exit 1; else on_case_failure "$?"; fi
grep -Fqx "restore_data|failed|9|failed to restart IoTDB after preparing historical backup ${TSBS_IOT_DATA_BACKUP_DIR}" "${fixture}/rows"
grep -Fq "failed to restart IoTDB" "${result_log_path}"
[ "$(wc -l < "${fixture}/rows")" -eq 5 ]
printf 'TSBS historical backup tests passed\n'
