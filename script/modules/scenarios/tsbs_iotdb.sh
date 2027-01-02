#!/usr/bin/env bash

# Run TSBS against a commit-specific TimechoDB package and persist each phase.
if [ -z "${BASH_VERSION:-}" ]; then
    echo "tsbs_iotdb requires bash" >&2
    return 1 2>/dev/null || exit 1
fi
if shopt -oq posix; then
    echo "tsbs_iotdb requires non-posix bash" >&2
    return 1 2>/dev/null || exit 1
fi

: "${INIT_PATH:=/root/zk_test}"
: "${ATMOS_PATH:=${INIT_PATH}/atmos-e}"
: "${REPOS_PATH:=/nasdata/repository/master}"
: "${TEST_INIT_PATH:=/data/qa}"
: "${TEST_IP:=127.0.0.1}"

readonly TEST_TYPE="tsbs_iotdb"
readonly SCENARIO_ID="tsbs_iotdb"
readonly TASK_TEST_TYPE="tsbs_iotdb"
readonly SCENARIO_FAILURE_POLICY="fail_fast"

SQL_DIALECT="${SQL_DIALECT:-table}"
USE_CASE="${USE_CASE:-devops}"
TIMESTAMP_PRECISION="${TIMESTAMP_PRECISION:-ms}"
SCALE="${SCALE:-100}"
SEED="${SEED:-123}"
TS_START="${TS_START:-2016-01-01T00:00:00Z}"
TS_END="${TS_END:-2016-01-31T00:00:00Z}"
LOG_INTERVAL="${LOG_INTERVAL:-1s}"
MAX_QUERIES="${MAX_QUERIES:-1000}"
NUM_WORKERS="${NUM_WORKERS:-4}"
DATABASE_HOST="${DATABASE_HOST:-127.0.0.1}"
DATABASE_PORT_WAS_SET="${DATABASE_PORT+x}"
DATABASE_PORT="${DATABASE_PORT:-6667}"
DATABASE_USER="${DATABASE_USER:-root}"
DATABASE_PWD="${DATABASE_PWD:-}"
DATABASE_PWD_EXPLICIT=0
[ -n "${DATABASE_PWD}" ] && DATABASE_PWD_EXPLICIT=1
DATABASE_NAME="${DATABASE_NAME:-}"
IOTDB_DN_HEAP="${IOTDB_DN_HEAP:-20G}"

readonly TSBS_DIR="${TSBS_DIR:-${INIT_PATH}/tsbs}"
readonly TSBS_BIN_DIR="${TSBS_BIN_DIR:-${TSBS_DIR}/bin}"
readonly TSBS_PACKAGE_ROOT="${TSBS_PACKAGE_ROOT:-${REPOS_PATH}}"
readonly TSBS_RESULT_ROOT="${TSBS_RESULT_ROOT:-${TEST_INIT_PATH}/tsbs_iotdb/results}"
readonly TSBS_INSTANCE_ROOT="${TSBS_INSTANCE_ROOT:-${TEST_INIT_PATH}/tsbs_iotdb/instances}"
readonly TSBS_GENERATED_DATA_ROOT="${TSBS_GENERATED_DATA_ROOT:-${TEST_INIT_PATH}/tsbs_iotdb/generated-data}"
readonly TSBS_DATA_BACKUP_ROOT="${TSBS_DATA_BACKUP_ROOT:-${TEST_INIT_PATH}/tsbs_iotdb/data_bk}"
readonly TSBS_IOT_DATA_BACKUP_DIR="${TSBS_IOT_DATA_BACKUP_DIR:-${TSBS_DATA_BACKUP_ROOT}/iot}"
readonly TSBS_DEVOPS_DATA_BACKUP_DIR="${TSBS_DEVOPS_DATA_BACKUP_DIR:-${TSBS_DATA_BACKUP_ROOT}/devops}"
readonly TSBS_QUERY_TS_END="${QUERY_TS_END:-$(date -u -d "${TS_END} + 1 second" '+%Y-%m-%dT%H:%M:%SZ')}"
readonly TSBS_PACKAGE_NAME="${TSBS_PACKAGE_NAME:-}"
readonly TSBS_LICENSE_FILE="${TSBS_LICENSE_FILE:-${ATMOS_PATH}/conf/${TEST_TYPE}/license}"
readonly TSBS_ENV_FILE="${TSBS_ENV_FILE:-${ATMOS_PATH}/conf/${TEST_TYPE}/env}"
readonly TSBS_READY_RETRIES="${TSBS_READY_RETRIES:-60}"
readonly TSBS_READY_INTERVAL_SECONDS="${TSBS_READY_INTERVAL_SECONDS:-5}"
readonly TSBS_STOP_TIMEOUT_SECONDS="${TSBS_STOP_TIMEOUT_SECONDS:-120}"

readonly -a SCENARIO_CASE_DIMENSIONS=(
    "model=${SQL_DIALECT}"
    "workload=devops,iot"
    "precision=${TIMESTAMP_PRECISION}"
)

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${MODULE_DIR}/../../common/runtime_common.sh"
source "${MODULE_DIR}/../result.sh"
source "${MODULE_DIR}/../results/tsbs_iotdb_result.sh"

readonly TSBS_BACKUP_ROOT="${TSBS_BACKUP_ROOT:-${BACKUP_PATH}}"

test_date_time=""
run_id=""
result_dir=""
instance_stage_dir=""
instance_dir=""
package_file=""
package_source_dir=""
package_version=""
commit_package_dir=""
query_end_time="${TSBS_QUERY_TS_END}"
instance_started=0
generated_data_key=""
generated_data_dir=""
generated_data_file=""
result_phase=""
result_query_type=""
result_status=""
result_exit_code=0
result_start_time=""
result_end_time=""
result_duration_ms=""
result_metrics_total=""
result_rows_total=""
result_metrics_per_second=""
result_rows_per_second=""
result_query_count=""
result_query_rate=""
result_p50_ms=""
result_p95_ms=""
result_p99_ms=""
result_min_ms=""
result_max_ms=""
result_summary_json=""
result_log_path=""
result_remark=""
tsbs_archive_completed=0
tsbs_result_paths_updated=0

# Return the historical IoTDB data directory for the current TSBS workload.
tsbs_data_backup_dir() {
    case "${USE_CASE}" in
        iot) printf '%s\n' "${TSBS_IOT_DATA_BACKUP_DIR}" ;;
        devops) printf '%s\n' "${TSBS_DEVOPS_DATA_BACKUP_DIR}" ;;
        *) log "unsupported TSBS workload for data backup: ${USE_CASE}"; return 20 ;;
    esac
}

# Check this scenario's local commands and TSBS executables.
ensure_runtime_dependencies() {
    require_commands awk bash cp date find flock grep jq lsof mkdir mktemp mv mysql readlink rm sed sha256sum sleep sort sudo tee timeout tr unzip
}

# Validate workload parameters before claiming a commit.
scenario_validate() {
    case "${SQL_DIALECT}" in
        table)
            case "${TIMESTAMP_PRECISION}" in
                ms|us|ns) ;;
                *) log "TIMESTAMP_PRECISION must be ms, us, or ns for table dialect"; return 20 ;;
            esac
            ;;
        tree)
            log "the devops and iot sequence requires table dialect"
            return 20
            ;;
        *) log "SQL_DIALECT must be table or tree"; return 20 ;;
    esac
    local setting=""
    for setting in SCALE MAX_QUERIES NUM_WORKERS DATABASE_PORT; do
        [[ "${!setting}" =~ ^[1-9][0-9]*$ ]] || { log "${setting} must be a positive integer"; return 20; }
    done
    [[ "${TSBS_READY_RETRIES}" =~ ^[1-9][0-9]*$ ]] || return 20
    [[ "${TSBS_READY_INTERVAL_SECONDS}" =~ ^[1-9][0-9]*$ ]] || return 20
    [[ "${TSBS_STOP_TIMEOUT_SECONDS}" =~ ^[1-9][0-9]*$ ]] || return 20
    date -u -d "${TS_START}" '+%Y-%m-%dT%H:%M:%SZ' >/dev/null 2>&1 || { log "invalid TS_START: ${TS_START}"; return 20; }
    date -u -d "${TS_END}" '+%Y-%m-%dT%H:%M:%SZ' >/dev/null 2>&1 || { log "invalid TS_END: ${TS_END}"; return 20; }
    date -u -d "${query_end_time}" '+%Y-%m-%dT%H:%M:%SZ' >/dev/null 2>&1 || { log "invalid QUERY_TS_END: ${query_end_time}"; return 20; }
}

# Apply each workload from the framework case matrix before preparing its instance.
before_case() {
    USE_CASE="${CASE_WORKLOAD}"
    result_phase=""
    result_status=""
    if [ "${instance_started}" -ne 0 ]; then
        log "cannot prepare ${USE_CASE}: the previous IoTDB instance is still running"
        return 1
    fi
    tsbs_archive_completed=0
    tsbs_result_paths_updated=0
    run_id=""
    result_dir=""
    instance_stage_dir=""
    instance_dir=""
    log "preparing TSBS ${USE_CASE} with a fresh IoTDB instance"
}

# Build the TSBS query matrix for the selected IoTDB dialect and use case.
tsbs_query_types() {
    if [ "${USE_CASE}" = "iot" ]; then
        printf '%s\n' \
            last-loc single-last-loc low-fuel high-load stationary-trucks \
            long-driving-sessions long-daily-sessions avg-vs-projected-fuel-consumption \
            avg-daily-driving-duration avg-daily-driving-session avg-load \
            daily-activity breakdown-frequency
    elif [ "${SQL_DIALECT}" = "tree" ]; then
        printf '%s\n' \
            single-groupby-1-1-1 single-groupby-1-1-12 cpu-max-all-1 cpu-max-all-8 \
            double-groupby-1 double-groupby-5 double-groupby-all groupby-orderby-limit \
            high-cpu-1 high-cpu-all lastpoint
    else
        printf '%s\n' \
            single-groupby-1-1-1 single-groupby-1-1-12 single-groupby-1-8-1 \
            single-groupby-5-1-1 single-groupby-5-1-12 single-groupby-5-8-1 \
            cpu-max-all-1 cpu-max-all-8 double-groupby-1 double-groupby-5 \
            double-groupby-all groupby-orderby-limit high-cpu-1 high-cpu-all lastpoint
        if (( SCALE >= 32 )); then
            printf '%s\n' cpu-max-all-32-24
        fi
    fi
}

# Return the package version from the release archive name.
package_version_from_name() {
    local name="${1##*/}"
    name="${name#timechodb-}"
    name="${name#iotdb-enterprise-}"
    name="${name%-bin.zip}"
    printf '%s\n' "${name}"
}

# Select the package located in the directory named for the claimed commit.
resolve_package() {
    local -a candidates=()

    [[ "${commit_id}" =~ ^[[:alnum:]_.-]+$ ]] || { log "unexpected commit id for package path: ${commit_id}"; return 20; }
    commit_package_dir="${TSBS_PACKAGE_ROOT}/${commit_id}"
    [ -d "${commit_package_dir}" ] || { log "missing commit-specific package directory: ${commit_package_dir}"; return 20; }

    # compile.sh publishes an unpacked distribution at
    # <repository>/<commit_id>/apache-iotdb. Use it directly when present.
    if [ -x "${commit_package_dir}/apache-iotdb/sbin/start-standalone.sh" ]; then
        package_source_dir="${commit_package_dir}/apache-iotdb"
        package_file="${package_source_dir}"
        package_version=""
        return 0
    fi
    if [ -x "${commit_package_dir}/sbin/start-standalone.sh" ]; then
        package_source_dir="${commit_package_dir}"
        package_file="${package_source_dir}"
        package_version=""
        return 0
    fi

    if [ -n "${TSBS_PACKAGE_NAME}" ]; then
        package_file="${commit_package_dir}/${TSBS_PACKAGE_NAME}"
        [ -f "${package_file}" ] || { log "missing TimechoDB package: ${package_file}"; return 20; }
    else
        while IFS= read -r -d '' candidate; do
            candidates+=("${candidate}")
        done < <(find "${commit_package_dir}" -maxdepth 1 -type f \( -name 'timechodb-*-bin.zip' -o -name 'iotdb-enterprise-*-bin.zip' \) -print0)
        [ "${#candidates[@]}" -eq 1 ] || { log "expected one TimechoDB binary zip in ${commit_package_dir}, found ${#candidates[@]}"; return 20; }
        package_file="${candidates[0]}"
    fi
    package_version="$(package_version_from_name "${package_file}")"
}

# Select the TimechoDB root password for the package generation.
select_database_password() {
    local version="${package_version%%-*}"
    local major=0
    local minor=0
    local patch=0
    local fix=0

    if [ -n "${DATABASE_PWD}" ]; then
        return 0
    fi
    IFS=. read -r major minor patch fix <<< "${version}"
    major="${major:-0}"
    minor="${minor:-0}"
    patch="${patch:-0}"
    fix="${fix:-0}"
    if (( major > 2 || (major == 2 && (minor > 0 || (minor == 0 && (patch > 6 || (patch == 6 && fix >= 1)))) ) )); then
        DATABASE_PWD="TimechoDB@2021"
    else
        DATABASE_PWD="root"
    fi
}

# Find a listener PID for one of this package's configured TCP ports.
port_listener_pids() {
    lsof -nP -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | sort -u
}

# Refuse to start if an unrelated process already owns an IoTDB port.
check_instance_ports() {
    local port=""
    local owners=""

    for port in $(instance_ports); do
        owners="$(port_listener_pids "${port}")"
        if [ -n "${owners}" ]; then
            log "port ${port} is already used by PID(s) ${owners}; stopping to avoid touching an existing instance"
            return 1
        fi
    done
}

# Confirm a listener belongs to the instance this scenario started.
instance_owns_ports() {
    local port=""
    local pid=""
    local owners=""
    local process_dir=""
    for port in $(instance_ports); do
        owners="$(port_listener_pids "${port}")"
        for pid in ${owners}; do
            process_dir="$(readlink -f "/proc/${pid}/cwd" 2>/dev/null || true)"
            [ "${process_dir}" = "${instance_dir}" ] || return 1
        done
    done
}

# List processes whose working directory is this isolated deployment.
instance_process_pids() {
    local process_cwd=""
    local pid=""
    local process_dir=""

    for process_cwd in /proc/[0-9]*/cwd; do
        [ -e "${process_cwd}" ] || continue
        pid="${process_cwd#/proc/}"
        pid="${pid%/cwd}"
        process_dir="$(readlink -f "${process_cwd}" 2>/dev/null || true)"
        if [ "${process_dir}" = "${instance_dir}" ]; then
            printf '%s\n' "${pid}"
        fi
    done
}

# Read all configured IoTDB listen and consensus ports from this package.
instance_ports() {
    awk -F= '
        /^[[:space:]]*#/ { next }
        {
            key = $1
            gsub(/[[:space:]]/, "", key)
        }
        key ~ /^(cn_internal_port|cn_consensus_port|cn_connection_port|cn_metric_prometheus_reporter_port|dn_rpc_port|dn_internal_port|dn_consensus_port|dn_data_region_consensus_port|dn_schema_region_consensus_port|dn_metric_prometheus_reporter_port|dn_mqtt_port|dn_rest_service_port|mqtt_port)$/ {
            value = $2
            gsub(/[[:space:]]/, "", value)
            if (value ~ /^[0-9]+$/) print value
        }
    ' "${instance_dir}"/conf/*.properties | sort -nu
}

# Stop and verify only the standalone instance started by this scenario.
stop_tsbs_iotdb() {
    local elapsed=0
    local dn_port=""
    local cn_port=""
    local port=""
    local all_ports_released=1
    local running_pids=""

    [ "${instance_started}" -eq 1 ] || return 0
    if ! instance_owns_ports; then
        log "IoTDB ports are no longer owned exclusively by ${instance_dir}; leaving processes untouched"
        return 1
    fi
    log "stopping TimechoDB instance ${instance_dir}"
    (cd "${instance_dir}" && bash "${instance_dir}/sbin/stop-standalone.sh") || true
    dn_port="$(awk -F= '$1 ~ /^[[:space:]]*dn_rpc_port[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); value=$2} END {print value}' "${instance_dir}"/conf/*.properties)"
    cn_port="$(awk -F= '$1 ~ /^[[:space:]]*cn_internal_port[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); value=$2} END {print value}' "${instance_dir}"/conf/*.properties)"
    dn_port="${dn_port:-6667}"
    cn_port="${cn_port:-10710}"
    while (( elapsed < TSBS_STOP_TIMEOUT_SECONDS )); do
        all_ports_released=1
        for port in $(instance_ports); do
            if [ -n "$(port_listener_pids "${port}")" ]; then
                all_ports_released=0
                break
            fi
        done
        running_pids="$(instance_process_pids)"
        if [ "${all_ports_released}" -eq 1 ] && [ -z "${running_pids}" ]; then
            instance_started=0
            return 0
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    log "TimechoDB did not stop fully after ${TSBS_STOP_TIMEOUT_SECONDS}s; ports ${dn_port}/${cn_port}, process PID(s) ${running_pids}"
    return 1
}

# Remove a partial archive created by this process after a copy failure.
discard_tsbs_archive_staging() {
    local staging_dir="$1"
    local expected_dir="${TSBS_BACKUP_ROOT}/.${run_id}.partial.$$"

    [ "${staging_dir}" = "${expected_dir}" ] || return 1
    path_is_safe "${staging_dir}" || return 1
    [ -e "${staging_dir}" ] || return 0
    sudo rm -rf -- "${staging_dir}"
}

# Copy phase logs, query summaries, and IoTDB logs to a unique NAS directory.
archive_tsbs_run() {
    local archive_dir="${TSBS_BACKUP_ROOT}/${run_id}"
    local staging_dir="${TSBS_BACKUP_ROOT}/.${run_id}.partial.$$"
    local result_file=""
    local -a result_files=()

    [ "${tsbs_archive_completed}" -eq 0 ] || return 0
    [[ "${run_id}" =~ ^[[:alnum:]_.-]+$ ]] || { log "invalid TSBS run id for archive: ${run_id}"; return 1; }
    case "${TSBS_BACKUP_ROOT}" in
        "${BACKUP_PATH}"|"${BACKUP_PATH}"/*) ;;
        *) log "refusing TSBS backup root outside ${BACKUP_PATH}: ${TSBS_BACKUP_ROOT}"; return 1 ;;
    esac
    path_is_safe "${archive_dir}" || { log "refusing unsafe TSBS backup path: ${archive_dir}"; return 1; }
    path_is_safe "${staging_dir}" || { log "refusing unsafe TSBS staging path: ${staging_dir}"; return 1; }
    [ ! -e "${archive_dir}" ] || { log "TSBS backup already exists, keeping local files: ${archive_dir}"; return 1; }
    [ ! -e "${staging_dir}" ] || { log "TSBS backup staging path already exists: ${staging_dir}"; return 1; }

    sudo mkdir -p -- "${TSBS_BACKUP_ROOT}" || return 1
    sudo mkdir -- "${staging_dir}" || return 1
    if ! sudo mkdir -p -- "${staging_dir}/results" "${staging_dir}/iotdb-logs"; then
        discard_tsbs_archive_staging "${staging_dir}" || true
        return 1
    fi

    if [ -d "${result_dir}" ]; then
        while IFS= read -r -d '' result_file; do
            result_files+=("${result_file}")
        done < <(find "${result_dir}" -maxdepth 1 -type f \
            ! -name 'tsbs-data.dat' ! -name 'queries-*.dat' -print0)
        if [ "${#result_files[@]}" -gt 0 ]; then
            if ! sudo cp -p -- "${result_files[@]}" "${staging_dir}/results/"; then
                discard_tsbs_archive_staging "${staging_dir}" || true
                return 1
            fi
        fi
    fi

    if [ -n "${instance_dir}" ] && [ -d "${instance_dir}/logs" ]; then
        if ! sudo cp -a -- "${instance_dir}/logs/." "${staging_dir}/iotdb-logs/"; then
            discard_tsbs_archive_staging "${staging_dir}" || true
            return 1
        fi
    fi
    if ! sudo mv -T -- "${staging_dir}" "${archive_dir}"; then
        discard_tsbs_archive_staging "${staging_dir}" || true
        return 1
    fi
    tsbs_archive_completed=1
    log "backed up TSBS results and IoTDB logs to ${archive_dir}"
}

# Keep database result links valid after their local files are removed.
update_tsbs_result_paths() {
    local archive_dir="${TSBS_BACKUP_ROOT}/${run_id}"
    local normalized_test_date=""

    [ "${tsbs_result_paths_updated}" -eq 0 ] || return 0
    normalized_test_date="$(normalize_datetime "${test_date_time}")"
    [[ "${commit_date_time}" =~ ^[0-9]+$ ]] &&
        [[ "${normalized_test_date}" =~ ^[0-9]+$ ]] || {
        log "cannot update TSBS result paths with invalid task timestamps"
        return 1
    }
    mysql_exec "UPDATE test_result_tsbs_iotdb
        SET instance_path = $(sql_quote "${archive_dir}"),
            log_path = CASE WHEN log_path IS NULL THEN NULL
                ELSE CONCAT($(sql_quote "${archive_dir}/results/"), SUBSTRING_INDEX(log_path, '/', -1)) END
        WHERE commit_date_time = ${commit_date_time}
          AND test_date_time = ${normalized_test_date}
          AND commit_id = $(sql_quote "${commit_id}")
          AND use_case = $(sql_quote "${USE_CASE}")" || return 1
    tsbs_result_paths_updated=1
}

# Remove only directories created under the expected run-specific local roots.
remove_tsbs_run_directory() {
    local root="$1"
    local path="$2"

    [ -e "${path}" ] || return 0
    [[ "${run_id}" =~ ^[[:alnum:]_.-]+$ ]] && [[ "${root}" = /* ]] && \
        [ "${path}" = "${root%/}/${run_id}" ] || {
        log "refusing to remove unexpected TSBS path: ${path}"
        return 1
    }
    sudo rm -rf -- "${path}"
}

# Stop the owned server, archive this run, then clean its local artifacts.
finalize_tsbs_run() {
    local stop_status=0

    [ -n "${run_id}" ] || return 0
    stop_tsbs_iotdb || stop_status=$?
    archive_tsbs_run || return 1
    update_tsbs_result_paths || return 1
    remove_tsbs_run_directory "${TSBS_RESULT_ROOT}" "${result_dir}" || return 1
    if [ "${stop_status}" -eq 0 ]; then
        remove_tsbs_run_directory "${TSBS_INSTANCE_ROOT}" "${instance_stage_dir}" || return 1
    else
        log "keeping local instance files because TimechoDB shutdown was not confirmed: ${instance_stage_dir}"
        return "${stop_status}"
    fi
}

# Restore the task selector and stop a still-running owned instance on exit.
tsbs_exit_cleanup() {
    if [ -n "${run_id}" ] && [[ "${generated_data_key}" =~ ^[[:xdigit:]]{64}$ ]]; then
        remove_tsbs_data_cache_path \
            "${TSBS_GENERATED_DATA_ROOT%/}/.${generated_data_key}.${run_id}.partial" || true
    fi
    finalize_tsbs_run || true
    restore_test_type_file
}

# Prepare an isolated deployment directory and unpack the selected release.
case_prepare() {
    local -a package_homes=()
    local binary_name=""
    local source_dir="${ATMOS_PATH}/conf/${TEST_TYPE}"

    [ "${instance_started}" -eq 0 ] || {
        log "refusing to prepare another workload while the previous IoTDB instance is running"
        return 1
    }
    resolve_package || return $?
    select_database_password
    for binary_name in tsbs_generate_data tsbs_generate_queries tsbs_load_iotdb tsbs_run_queries_iotdb; do
        if [ ! -x "${TSBS_BIN_DIR}/${binary_name}" ]; then
            log "missing or non-executable TSBS binary: ${TSBS_BIN_DIR}/${binary_name}"
            return 20
        fi
    done
    run_id="${commit_id}_${test_date_time}_${CASE_WORKLOAD}_$$"
    result_dir="${TSBS_RESULT_ROOT}/${run_id}"
    instance_stage_dir="${TSBS_INSTANCE_ROOT}/${run_id}"
    [ ! -e "${result_dir}" ] || { log "result directory already exists: ${result_dir}"; return 20; }
    [ ! -e "${instance_stage_dir}" ] || { log "instance directory already exists: ${instance_stage_dir}"; return 20; }
    mkdir -p "${result_dir}" "${instance_stage_dir}"
    if [ -n "${package_source_dir}" ]; then
        cp -a "${package_source_dir}/." "${instance_stage_dir}/" || return 1
    else
        unzip -q "${package_file}" -d "${instance_stage_dir}" || return 1
    fi

    if [ -x "${instance_stage_dir}/sbin/start-standalone.sh" ]; then
        package_homes+=("${instance_stage_dir}")
    else
        while IFS= read -r -d '' candidate; do
            if [ -x "${candidate}/sbin/start-standalone.sh" ]; then
                package_homes+=("${candidate}")
            fi
        done < <(find "${instance_stage_dir}" -mindepth 1 -maxdepth 1 -type d -print0)
    fi
    [ "${#package_homes[@]}" -eq 1 ] || { log "expected one standalone package under ${instance_stage_dir}, found ${#package_homes[@]}"; return 20; }
    instance_dir="${package_homes[0]}"
    [ -f "${instance_dir}/sbin/stop-standalone.sh" ] || { log "missing standalone stop script under ${instance_dir}"; return 20; }
    [ -f "${instance_dir}/sbin/start-cli.sh" ] || { log "missing IoTDB CLI under ${instance_dir}"; return 20; }
    if [ -z "${DATABASE_PORT_WAS_SET}" ]; then
        DATABASE_PORT="$(awk -F= '$1 ~ /^[[:space:]]*dn_rpc_port[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); value=$2} END {print value}' "${instance_dir}"/conf/*.properties)"
        DATABASE_PORT="${DATABASE_PORT:-6667}"
    fi

    mkdir -p "${instance_dir}/activation" || return 1
    if [ -f "${TSBS_LICENSE_FILE}" ]; then
        cp -f "${TSBS_LICENSE_FILE}" "${instance_dir}/activation/license" || return 1
    elif [ -f "${source_dir}/license" ]; then
        cp -f "${source_dir}/license" "${instance_dir}/activation/license" || return 1
    fi
    [ -s "${instance_dir}/activation/license" ] || { log "missing TimechoDB license: ${TSBS_LICENSE_FILE}"; return 20; }
    if [ -f "${TSBS_ENV_FILE}" ]; then
        cp -f "${TSBS_ENV_FILE}" "${instance_dir}/.env" || return 1
    elif [ -f "${source_dir}/env" ]; then
        cp -f "${source_dir}/env" "${instance_dir}/.env" || return 1
    fi
    log "selected package ${package_file} for commit ${commit_id}"
    log "deployment path ${instance_dir}"
}

# Configure DataNode heap memory for the benchmark host.
iotdb_configure() {
    local datanode_env="${instance_dir}/conf/datanode-env.sh"
    local properties_file="${instance_dir}/conf/iotdb-system.properties"

    [ -f "${datanode_env}" ] || { log "missing DataNode environment file: ${datanode_env}"; return 20; }
    [ -f "${properties_file}" ] || { log "missing IoTDB properties file: ${properties_file}"; return 20; }
    set_iotdb_datanode_heap_memory "${datanode_env}" "${IOTDB_DN_HEAP}"
    append_iotdb_metric_properties "${properties_file}" "${TEST_TYPE}"
    append_iotdb_compaction_disabled_properties "${properties_file}"
}

# Start standalone and wait for the package to accept CLI connections.
iotdb_start() {
    local attempt=0
    local output=""
    local password=""
    local -a password_candidates=("${DATABASE_PWD}")

    if [ "${DATABASE_PWD_EXPLICIT}" -eq 0 ]; then
        if [ "${DATABASE_PWD}" = "root" ]; then
            password_candidates+=("TimechoDB@2021")
        else
            password_candidates+=("root")
        fi
    fi

    check_instance_ports || return 1
    log "starting standalone TimechoDB with DataNode heap ${IOTDB_DN_HEAP}"
    instance_started=1
    (cd "${instance_dir}" && bash "${instance_dir}/sbin/start-standalone.sh") \
        >"${result_dir}/start-standalone.log" 2>&1 || return 1

    for ((attempt = 1; attempt <= TSBS_READY_RETRIES; attempt++)); do
        for password in "${password_candidates[@]}"; do
            output="$(timeout 15s bash "${instance_dir}/sbin/start-cli.sh" \
                -h "${DATABASE_HOST}" -p "${DATABASE_PORT}" \
                -u "${DATABASE_USER}" -pw "${password}" \
                -e "show cluster" 2>&1 || true)"
            if printf '%s\n' "${output}" | grep -Fq 'Total line number = 2'; then
                DATABASE_PWD="${password}"
                printf '%s\n' "${output}" >"${result_dir}/startup-check.log"
                output="$(timeout 15s bash "${instance_dir}/sbin/start-cli.sh" \
                    -h "${DATABASE_HOST}" -p "${DATABASE_PORT}" \
                    -u "${DATABASE_USER}" -pw "${DATABASE_PWD}" \
                    -e "show version" 2>&1)" || return 1
                printf '%s\n' "${output}" >"${result_dir}/show-version.log"
                if [ -z "$(trim "${output}")" ]; then
                    log "show version returned no version information for commit ${commit_id}"
                    return 1
                fi
                log "show version captured for package commit ${commit_id}"
                return 0
            fi
        done
        sleep "${TSBS_READY_INTERVAL_SECONDS}"
    done
    printf '%s\n' "${output}" >"${result_dir}/startup-check.log"
    log "TimechoDB did not become ready after ${TSBS_READY_RETRIES} checks"
    return 1
}

# Reset metrics before writing one phase result.
reset_phase_result() {
    result_query_type=""
    result_status="running"
    result_exit_code=0
    result_start_time="$(current_datetime)"
    result_end_time=""
    result_duration_ms=""
    result_metrics_total=""
    result_rows_total=""
    result_metrics_per_second=""
    result_rows_per_second=""
    result_query_count=""
    result_query_rate=""
    result_p50_ms=""
    result_p95_ms=""
    result_p99_ms=""
    result_min_ms=""
    result_max_ms=""
    result_summary_json=""
    result_log_path=""
    result_remark=""
}

# Parse TSBS load summary lines into result columns.
parse_load_summary() {
    local summary=""
    local metrics_line=""
    local rows_line=""
    local metrics_total=""
    local metrics_seconds=""
    local metrics_rate=""
    local rows_total=""
    local rows_seconds=""
    local rows_rate=""

    metrics_line="$(awk '$1 == "loaded" && $3 == "metrics" {print; exit}' "${result_log_path}")"
    rows_line="$(awk '$1 == "loaded" && $3 == "rows" {print; exit}' "${result_log_path}")"
    [ -n "${metrics_line}" ] || return 1
    read -r _ metrics_total _ _ metrics_seconds _ _ _ _ _ metrics_rate <<< "${metrics_line}"
    metrics_seconds="${metrics_seconds%sec}"
    metrics_rate="${metrics_rate%/sec)}"
    result_metrics_total="${metrics_total}"
    result_metrics_per_second="${metrics_rate}"
    result_duration_ms="$(awk -v value="${metrics_seconds}" 'BEGIN {printf "%.0f", value * 1000}')"

    if [ -n "${rows_line}" ]; then
        read -r _ rows_total _ _ rows_seconds _ _ _ _ _ rows_rate <<< "${rows_line}"
        rows_seconds="${rows_seconds%sec}"
        rows_rate="${rows_rate%/sec)}"
        result_rows_total="${rows_total}"
        result_rows_per_second="${rows_rate}"
        summary="metrics=${metrics_total}; rows=${rows_total}; load_seconds=${metrics_seconds}; row_seconds=${rows_seconds}"
    else
        summary="metrics=${metrics_total}; load_seconds=${metrics_seconds}"
    fi
    result_remark="${summary}"
}

# Parse the structured query runner output and preserve its complete summary.
parse_query_summary() {
    local json_file="$1"
    local parsed=""

    [ -f "${json_file}" ] || return 1
    parsed="$(jq -er '
        [
          (.DurationMillis // ""),
          (.Totals.overallQueryRates.all_queries // ""),
          (.Totals.overallQuantiles.all_queries.q0 // ""),
          (.Totals.overallQuantiles.all_queries.q50 // ""),
          (.Totals.overallQuantiles.all_queries.q95 // ""),
          (.Totals.overallQuantiles.all_queries.q99 // ""),
          (.Totals.overallQuantiles.all_queries.q100 // "")
        ] | @tsv
    ' "${json_file}")" || return 1
    IFS=$'\t' read -r \
        result_duration_ms result_query_rate result_min_ms result_p50_ms \
        result_p95_ms result_p99_ms result_max_ms <<< "${parsed}"
    result_query_count="${MAX_QUERIES}"
    result_summary_json="$(jq -c . "${json_file}")"
    [ -n "${result_duration_ms}" ] || return 1
    [ -n "${result_summary_json}" ]
}

# Persist the current TSBS phase, including its log and workload parameters.
persist_phase_result() {
    result_end_time="$(current_datetime)"
    if [ -n "${result_start_time}" ]; then
        result_duration_ms="${result_duration_ms:-$(( ($(datetime_to_epoch "${result_end_time}") - $(datetime_to_epoch "${result_start_time}")) * 1000 ))}"
    fi
    result_writer tsbs_iotdb
}

# Execute one TSBS command and persist its status even when the command fails.
run_tsbs_phase() {
    local phase="$1"
    local query_type="$2"
    local log_name="$3"
    shift 3
    local command_status=0

    result_phase="${phase}"
    reset_phase_result
    result_query_type="${query_type}"
    result_log_path="${result_dir}/${log_name}"
    printf '[%s] %s\n' "$(current_datetime)" "${phase}${query_type:+ ${query_type}}" | tee "${result_log_path}"
    if "$@" 2>&1 | tee -a "${result_log_path}"; then
        command_status=0
        result_status="done"
    else
        command_status=$?
        result_status="failed"
        result_exit_code="${command_status}"
    fi

    if [ "${command_status}" -eq 0 ] && [ "${phase}" = "write" ]; then
        parse_load_summary || {
            result_status="failed"
            result_exit_code=1
            result_remark="TSBS loader did not emit its expected metrics summary"
            command_status=1
        }
    elif [ "${command_status}" -eq 0 ] && [ "${phase}" = "query" ]; then
        parse_query_summary "${result_json_file}" || {
            result_status="failed"
            result_exit_code=1
            result_remark="TSBS query JSON summary could not be parsed"
            command_status=1
        }
    fi

    persist_phase_result || return 60
    return "${command_status}"
}

# Build a data-cache key from every input that affects generated TSBS data.
tsbs_data_cache_key() {
    local generator_checksum=""

    generator_checksum="$(sha256sum -- "${TSBS_BIN_DIR}/tsbs_generate_data")" || return 1
    generator_checksum="${generator_checksum%% *}"
    printf '%s\0' \
        "iotdb" "${SQL_DIALECT}" "${TIMESTAMP_PRECISION}" "${USE_CASE}" \
        "${SEED}" "${SCALE}" "${TS_START}" "${TS_END}" "${LOG_INTERVAL}" \
        "${generator_checksum}" | sha256sum | awk '{print $1}'
}

# Accept only a complete cache whose manifest matches its content key.
tsbs_data_cache_is_valid() {
    local cache_dir="$1"
    local cache_key="$2"
    local stored_key=""

    [ -s "${cache_dir}/tsbs-data.dat" ] && [ -f "${cache_dir}/manifest" ] || return 1
    IFS= read -r stored_key < "${cache_dir}/manifest" || return 1
    [ "${stored_key}" = "${cache_key}" ]
}

# Remove only the generated data cache or staging directory for this key.
remove_tsbs_data_cache_path() {
    local path="$1"
    local expected_path=""

    case "${path}" in
        "${TSBS_GENERATED_DATA_ROOT%/}/${generated_data_key}"|\
        "${TSBS_GENERATED_DATA_ROOT%/}/.${generated_data_key}.${run_id}.partial")
            expected_path="${path}"
            ;;
        *)
            log "refusing to remove unexpected generated data path: ${path}"
            return 1
            ;;
    esac
    [[ "${TSBS_GENERATED_DATA_ROOT}" = /* ]] &&
        [ "${TSBS_GENERATED_DATA_ROOT}" != "/" ] &&
        [[ "${generated_data_key}" =~ ^[[:xdigit:]]{64}$ ]] || return 1
    [ -e "${expected_path}" ] || return 0
    sudo rm -rf -- "${expected_path}"
}

# Record a cache hit as a completed data-generation phase for this run.
record_tsbs_data_cache_hit() {
    result_phase="generate_data"
    reset_phase_result
    result_status="done"
    result_start_time="$(current_datetime)"
    result_log_path="${result_dir}/01-generate-data.log"
    result_remark="reused TSBS data cache ${generated_data_key}"
    printf '[%s] Reusing generated TSBS data at %s\n' \
        "$(current_datetime)" "${generated_data_file}" | tee "${result_log_path}"
    persist_phase_result
}

# Inspect or populate the cache while holding its process-safe lock.
ensure_tsbs_data_cache_locked() {
    local staging_dir="${TSBS_GENERATED_DATA_ROOT%/}/.${generated_data_key}.${run_id}.partial"
    local manifest_file=""
    local command_status=0

    generated_data_dir="${TSBS_GENERATED_DATA_ROOT%/}/${generated_data_key}"
    generated_data_file="${generated_data_dir}/tsbs-data.dat"
    if tsbs_data_cache_is_valid "${generated_data_dir}" "${generated_data_key}"; then
        log "reusing generated TSBS data at ${generated_data_file}"
        record_tsbs_data_cache_hit
        return $?
    fi

    if [ -e "${generated_data_dir}" ]; then
        log "generated TSBS data cache is incomplete; regenerating ${generated_data_dir}"
        remove_tsbs_data_cache_path "${generated_data_dir}" || return 1
    else
        log "no generated TSBS data cache found; generating data for ${generated_data_key}"
    fi
    [ ! -e "${staging_dir}" ] || remove_tsbs_data_cache_path "${staging_dir}" || return 1
    mkdir "${staging_dir}" || return 1

    if run_tsbs_phase generate_data "" 01-generate-data.log \
        "${TSBS_BIN_DIR}/tsbs_generate_data" \
        --format=iotdb --sql-dialect="${SQL_DIALECT}" \
        --timestamp-precision="${TIMESTAMP_PRECISION}" \
        --use-case="${USE_CASE}" --seed="${SEED}" --scale="${SCALE}" \
        --timestamp-start="${TS_START}" --timestamp-end="${TS_END}" \
        --log-interval="${LOG_INTERVAL}" --file="${staging_dir}/tsbs-data.dat"; then
        :
    else
        command_status=$?
        remove_tsbs_data_cache_path "${staging_dir}" || true
        return "${command_status}"
    fi
    if [ ! -s "${staging_dir}/tsbs-data.dat" ]; then
        log "TSBS data generator produced an empty file"
        remove_tsbs_data_cache_path "${staging_dir}" || true
        return 1
    fi

    manifest_file="${staging_dir}/manifest"
    if ! printf '%s\n' "${generated_data_key}" > "${manifest_file}"; then
        remove_tsbs_data_cache_path "${staging_dir}" || true
        return 1
    fi
    if ! mv -T -- "${staging_dir}" "${generated_data_dir}"; then
        remove_tsbs_data_cache_path "${staging_dir}" || true
        return 1
    fi
    generated_data_file="${generated_data_dir}/tsbs-data.dat"
    log "saved generated TSBS data to ${generated_data_file}"
}

# Resolve the persistent data path and serialize cache creation across runs.
prepare_tsbs_data_file() {
    local lock_file=""
    local lock_fd=""
    local status=0

    [[ "${TSBS_GENERATED_DATA_ROOT}" = /* ]] &&
        [ "${TSBS_GENERATED_DATA_ROOT}" != "/" ] || {
        log "TSBS_GENERATED_DATA_ROOT must be an absolute non-root path"
        return 20
    }
    generated_data_key="$(tsbs_data_cache_key)" || return 1
    [[ "${generated_data_key}" =~ ^[[:xdigit:]]{64}$ ]] || {
        log "could not calculate a valid TSBS data cache key"
        return 1
    }
    mkdir -p -- "${TSBS_GENERATED_DATA_ROOT}" || return 1
    lock_file="${TSBS_GENERATED_DATA_ROOT%/}/.generation.lock"
    exec {lock_fd}> "${lock_file}" || return 1
    if ! flock -x "${lock_fd}"; then
        exec {lock_fd}>&-
        return 1
    fi

    ensure_tsbs_data_cache_locked || status=$?
    flock -u "${lock_fd}" || status=1
    exec {lock_fd}>&-
    return "${status}"
}

# Permit first-time backup creation under the TSBS backup root or existing test paths.
tsbs_backup_creation_allowed() {
    local backup_dir="$1"  # Already canonicalized by the caller.
    local backup_root=""

    path_is_safe "${backup_dir}" && return 0
    [[ "${TSBS_DATA_BACKUP_ROOT}" = /* ]] || return 1
    backup_root="$(readlink -m -- "${TSBS_DATA_BACKUP_ROOT}")" || return 1
    [[ "${backup_root}" != / && "${backup_dir}" = "${backup_root}"/* ]]
}

# Publish a complete snapshot. An interrupted copy must never become a restore source.
save_tsbs_data_backup() {
    local source_data="$1"
    local backup_dir="$2"
    local staging_dir=""

    sudo mkdir -p -- "${backup_dir%/*}/" || return 1
    staging_dir="$(sudo mktemp -d -- "${backup_dir}.partial.XXXXXXXX")" || return 1
    if sudo cp -a -- "${source_data}/." "${staging_dir}/" &&
        sudo mv -T -- "${staging_dir}" "${backup_dir}"; then
        return 0
    fi
    sudo rm -rf -- "${staging_dir}"
    return 1
}

# Replace the fresh instance data with the selected historical backup.
restore_tsbs_historical_data() {
    local backup_dir=""
    local target_data="${instance_dir}/data"
    local resolved_data=""
    local backup_entry=""
    local success_remark=""

    result_phase="restore_data"
    reset_phase_result
    result_log_path="${result_dir}/03-restore-data.log"
    result_remark="invalid historical TSBS backup directory for ${USE_CASE}"
    backup_dir="$(tsbs_data_backup_dir)" || return $?
    result_remark="historical TSBS backup must be an absolute non-root directory: ${backup_dir}"
    [[ "${backup_dir}" = /* ]] || return 20
    backup_dir="$(readlink -m -- "${backup_dir}")" || return 20
    [[ "${backup_dir}" != / ]] || return 20
    [[ "${target_data}" = "${instance_stage_dir%/}"/*/data ||
        "${target_data}" = "${instance_stage_dir%/}/data" ]] || {
        result_remark="refusing to replace data outside the isolated TSBS instance: ${target_data}"
        return 1
    }
    resolved_data="$(readlink -m -- "${target_data}")" || return 1
    if [[ "${backup_dir}/" = "${resolved_data}/"* || "${resolved_data}/" = "${backup_dir}/"* ]]; then
        result_remark="historical TSBS backup overlaps live data: ${backup_dir}"
        return 20
    fi
    if [ -e "${backup_dir}" ]; then
        result_remark="failed to inspect historical TSBS data backup directory: ${backup_dir}"
        [ -d "${backup_dir}" ] || return 1
        backup_entry="$(find "${backup_dir}" -mindepth 1 -print -quit)" || return 1
    fi
    if [ -z "${backup_entry}" ]; then
        result_remark="refusing to create TSBS data backup outside the allowed backup and test paths: ${backup_dir}"
        tsbs_backup_creation_allowed "${backup_dir}" || return 1
    fi

    log "preparing historical TSBS data at ${backup_dir}" | tee "${result_log_path}"
    result_remark="could not stop IoTDB before accessing historical backup ${backup_dir}"
    stop_tsbs_iotdb || return $?
    if [ -z "${backup_entry}" ]; then
        result_remark="failed to save loaded TSBS data to ${backup_dir}"
        save_tsbs_data_backup "${target_data}" "${backup_dir}" || return 1
        success_remark="created historical TSBS data backup from the current load at ${backup_dir}"
    else
        result_remark="failed to clear fresh IoTDB data directory: ${target_data}"
        sudo rm -rf -- "${target_data}" || return 1
        result_remark="failed to recreate IoTDB data directory: ${target_data}"
        sudo mkdir -p -- "${target_data}" || return 1
        result_remark="failed to copy historical TSBS data from ${backup_dir}"
        sudo cp -a -- "${backup_dir}/." "${target_data}/" || return 1
        success_remark="restored historical TSBS data from ${backup_dir}"
    fi
    log "${success_remark}, restarting IoTDB before queries" | tee -a "${result_log_path}"
    result_remark="failed to restart IoTDB after preparing historical backup ${backup_dir}"
    iotdb_start || return $?
    result_status="done"
    result_remark="${success_remark}"
    persist_phase_result || return 60
}

# Generate deterministic data, load the database, optionally restore historical data, and run queries.
scenario_case_execute() {
    local query_type=""
    local data_file=""
    local query_file=""
    local query_json=""
    local -a query_types=()

    query_types=( $(tsbs_query_types) )
    TSBS_DATABASE_NAME="${DATABASE_NAME}"
    if [ -z "${TSBS_DATABASE_NAME}" ]; then
        TSBS_DATABASE_NAME="atmos_tsbs_${USE_CASE}"
    fi
    [[ "${TSBS_DATABASE_NAME}" =~ ^[[:alpha:]_][[:alnum:]_]*$ ]] || { log "invalid DATABASE_NAME: ${TSBS_DATABASE_NAME}"; return 20; }
    DATABASE_NAME="${TSBS_DATABASE_NAME}"

    log "TSBS ${USE_CASE}/${SQL_DIALECT}: scale=${SCALE}, interval=${LOG_INTERVAL}, workers=${NUM_WORKERS}, query_count=${MAX_QUERIES}"
    prepare_tsbs_data_file || return $?
    data_file="${generated_data_file}"

    for query_type in "${query_types[@]}"; do
        query_file="${result_dir}/queries-${query_type}.dat"
        run_tsbs_phase generate_query "${query_type}" "generate-${query_type}.log" \
            "${TSBS_BIN_DIR}/tsbs_generate_queries" \
            --format=iotdb --sql-dialect="${SQL_DIALECT}" \
            --timestamp-precision="${TIMESTAMP_PRECISION}" \
            --use-case="${USE_CASE}" --seed="${SEED}" --scale="${SCALE}" \
            --timestamp-start="${TS_START}" --timestamp-end="${query_end_time}" \
            --queries="${MAX_QUERIES}" --query-type="${query_type}" \
            --file="${query_file}" || return $?
    done

    run_tsbs_phase write "" 02-load.log "${TSBS_BIN_DIR}/tsbs_load_iotdb" \
        --host="${DATABASE_HOST}" --port="${DATABASE_PORT}" \
        --user="${DATABASE_USER}" --password="${DATABASE_PWD}" \
        --db-name="${DATABASE_NAME}" --sql-dialect="${SQL_DIALECT}" \
        --timestamp-precision="${TIMESTAMP_PRECISION}" \
        --workers="${NUM_WORKERS}" --do-create-db=true --do-abort-on-exist=true \
        --file="${data_file}" || return $?

    restore_tsbs_historical_data || return $?

    for query_type in "${query_types[@]}"; do
        query_file="${result_dir}/queries-${query_type}.dat"
        query_json="${result_dir}/query-${query_type}.json"
        result_json_file="${query_json}"
        run_tsbs_phase query "${query_type}" "query-${query_type}.log" \
            "${TSBS_BIN_DIR}/tsbs_run_queries_iotdb" \
            --host="${DATABASE_HOST}" --port="${DATABASE_PORT}" \
            --user="${DATABASE_USER}" --password="${DATABASE_PWD}" \
            --db-name="${DATABASE_NAME}" --sql-dialect="${SQL_DIALECT}" \
            --timestamp-precision="${TIMESTAMP_PRECISION}" \
            --workers="${NUM_WORKERS}" --max-queries="${MAX_QUERIES}" \
            --results-file="${query_json}" --file="${query_file}" || return $?
    done
}

# Record startup, deployment, or framework phase failures to the result table.
on_case_failure() {
    local status="${1:-1}"
    local last_phase="${result_phase}"

    if [ -z "${result_phase}" ] || [ "${result_status}" = "done" ]; then
        result_phase="case"
        reset_phase_result
        result_status="failed"
        result_exit_code="${status}"
        if [ -n "${last_phase}" ]; then
            result_remark="case failed (last TSBS phase: ${last_phase})"
        else
            result_remark="case failed before starting a TSBS phase"
        fi
        persist_phase_result || true
    elif [ "${result_status}" = "running" ]; then
        result_status="failed"
        result_exit_code="${status}"
        result_remark="${result_remark:-case stopped during ${result_phase}}"
        if [ -n "${result_log_path}" ]; then
            log "${result_remark}" | tee -a "${result_log_path}" >&2
        fi
        persist_phase_result || true
    fi
    stop_tsbs_iotdb || true
}

# Finalize successful and failed runs after the framework records their status.
after_case() {
    finalize_tsbs_run
}

# Prepare shared task dependencies and restore scheduler state on exit.
scenario_task_prepare() {
    trap tsbs_exit_cleanup EXIT
    ensure_runtime_dependencies
    check_password
    mark_test_in_progress
}

# Claim the next commit and establish run-specific storage paths.
scenario_task_claim() {
    fetch_next_commit || return 1
    test_date_time="$(date +%Y%m%d%H%M%S)"
    TASK_CTX[commit_id]="${commit_id}"
    TASK_CTX[author]="${author}"
    TASK_CTX[commit_date_time]="${commit_date_time}"
    task_context_capture
}

# Update MySQL task status through the shared lifecycle adapter.
scenario_task_mark_running() { task_mark_running; }

# Mark successful commits complete and skip older pending commits.
scenario_task_finish_success() {
    task_finish_success || return $?
    if [ "${author}" != "Timecho" ]; then
        task_skip_older
    fi
}

# Mark failed package, deployment, write, or query runs in MySQL.
scenario_task_finish_failure() { task_finish_failure; }
