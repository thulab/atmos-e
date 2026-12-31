#!/usr/bin/env bash
# 轮询 IoTDB 仓库提交，编译新版本、发布构建产物并登记测试任务。
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi
if shopt -oq posix; then
    exec bash "${BASH_SOURCE[0]}" "$@"
fi

set -u
set -o pipefail

ACCOUNT="${ACCOUNT:-root}"
test_type="compile"

INIT_PATH="${INIT_PATH:-/root/zk_test}"
IOTDB_PATH="${IOTDB_PATH:-${INIT_PATH}/timechodb}"
FILENAME="${FILENAME:-${INIT_PATH}/gitlog.txt}"
REPO_PATH="${REPO_PATH:-/nasdata/repository/master}"
REPO_PATH_EX="${REPO_PATH_EX:-/ex_nasdata/repository/master}"
IOTDB_REMOTE="${IOTDB_REMOTE:-origin}"
IOTDB_BRANCH="${IOTDB_BRANCH:-master}"
COMPILE_COMMIT_WINDOW="${COMPILE_COMMIT_WINDOW:-11}"
COMPILE_COMMIT_ID_LENGTH="${COMPILE_COMMIT_ID_LENGTH:-8}"
COMPILE_MVN_ARGS="${COMPILE_MVN_ARGS:-clean package -DskipTests -am -pl distribution}"
IP_LIST=(172.20.70.22 172.20.70.23 172.20.70.24 172.20.70.7 172.20.70.8 172.20.70.9 172.20.70.28 172.20.70.37 172.20.70.39 172.20.70.41 172.20.70.43 172.20.70.50 172.20.31.45 172.20.31.58)
IP_CHECK_INTERVAL_SECONDS="${IP_CHECK_INTERVAL_SECONDS:-3600}"

MYSQLHOSTNAME="${MYSQLHOSTNAME:-111.200.37.158}"
PORT="${PORT:-13306}"
USERNAME="${USERNAME:-iotdbatm}"
PASSWORD="${ATMOS_DB_PASSWORD:-}"
DBNAME="${DBNAME:-QA_ATM}"
TABLENAME="${TABLENAME:-commit_history}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ATMOS_PATH="${ATMOS_PATH:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
COMMON_DIR="${ATMOS_PATH}/script/common"
IP_CHECK_TIMESTAMP_FILE="${IP_CHECK_TIMESTAMP_FILE:-${INIT_PATH}/compile-ip-check.timestamp}"
# shellcheck source=script/common/shell_common.sh
source "${COMMON_DIR}/shell_common.sh"
# shellcheck source=script/common/precise_test_common.sh
source "${COMMON_DIR}/precise_test_common.sh"

COMPILE_STATUS_COLUMNS=(
    "${PRECISE_TEST_STATUS_COLUMNS[@]}"
    insert_records
    restart_db
    count_ts
    last_cache_query
)

# 检查编译、数据库、版本控制和通知所需的外部命令。
ensure_dependencies() {
    require_commands awk cp curl cut date find git mkdir mysql ping rm sed timeout tr mvn
}

# 根据错误类别生成并发送钉钉或邮件通知。
sendEmail() {
    local error_type="$1"
    local date_time=""
    local test_label="${TEST_TYPE:-性能测试}"
    local headline=""
    local msgbody=""
    local dingtalk_token="${DINGTALK_ACCESS_TOKEN:-f2d691d45da9a0307af8bbd853e90d0785dbaa3a3b0219dd2816882e19859e62}"
    local dingtalk_secret="${DINGTALK_SECRET:-}"
    local dingtalk_url="${DINGTALK_WEBHOOK_URL:-https://oapi.dingtalk.com/robot/send?access_token=${dingtalk_token}}"
    local timestamp=""
    local string_to_sign=""
    local sign=""
    local json_data=""
    local curl_output=""
    local curl_status=0
    local http_code=""
    local response_body=""
    local errcode=""
    local errmsg=""

    date_time="$(date '+%Y-%m-%d %H:%M:%S')"
    case "${error_type}" in
        1)
            msgbody="[Atmos性能测试告警]\n Error type: ${test_type} code update failed\n Time: ${date_time}"
            ;;
        2)
            msgbody="[Atmos性能测试告警]\n Error type: ${test_type} compile failed\n Time: ${date_time}\n Commit: ${commit_id:-N/A}\nAuthor: ${author:-N/A}"
            ;;
        3)
            msgbody="[Atmos性能测试告警]\n Error type: ${test_type} IP unreachable\n IP: ${ip}\n Time: ${date_time}"
            ;;
        *)
            msgbody="[Atmos性能测试告警]\n Error type: ${test_type} unknown failure\n Time: ${date_time}"
            ;;
    esac


    if [ -n "${dingtalk_secret}" ]; then
        require_command openssl
        require_command base64
        timestamp="$(($(date +%s) * 1000))"
        string_to_sign="${timestamp}"$'\n'"${dingtalk_secret}"
        sign="$(
            printf '%s' "${string_to_sign}" |
                openssl dgst -sha256 -hmac "${dingtalk_secret}" -binary |
                base64 |
                tr -d '\n' |
                jq -s -R -r @uri
        )"
        dingtalk_url="${dingtalk_url}&timestamp=${timestamp}&sign=${sign}"
    fi

    json_data="$(jq -nc --arg content "${msgbody}" '{msgtype: "text", text: {content: $content}}')"
    curl_output="$(
        curl -sS -X POST \
            -H 'Content-Type: application/json' \
            -d "${json_data}" \
            -w '\n%{http_code}' \
            "${dingtalk_url}"
    )"
    curl_status=$?
    if [ "${curl_status}" -ne 0 ]; then
        log "钉钉告警发送失败: curl exit code=${curl_status}"
        return 1
    fi

    http_code="${curl_output##*$'\n'}"
    response_body="${curl_output%$'\n'*}"
    if [ "${response_body}" = "${curl_output}" ]; then
        response_body=""
    fi

    if [ "${http_code}" != "200" ]; then
        log "钉钉告警发送失败: HTTP ${http_code}, response=${response_body:-<empty>}"
        return 1
    fi

    errcode="$(printf '%s' "${response_body}" | jq -r '.errcode // empty' 2>/dev/null || true)"
    errmsg="$(printf '%s' "${response_body}" | jq -r '.errmsg // empty' 2>/dev/null || true)"
    if [ -n "${errcode}" ] && [ "${errcode}" != "0" ]; then
        log "钉钉告警发送失败: errcode=${errcode}, errmsg=${errmsg:-unknown}, response=${response_body:-<empty>}"
        return 1
    fi

    log "已发送钉钉告警通知: ${headline}"
    [ -n "${errmsg}" ] && log "钉钉响应: ${errmsg}"
    return 0
}

# 同步 IoTDB 源码仓库到指定远程分支。
sync_source_repo() {
    [ -d "${IOTDB_PATH}/.git" ] || die "IOTDB_PATH is not a git repo: ${IOTDB_PATH}"

    cd "${IOTDB_PATH}" || die "failed to cd to ${IOTDB_PATH}"
    timeout 100s git fetch --all || {
        sendEmail 1
        die "git fetch failed"
    }
    timeout 100s git reset --hard "${IOTDB_REMOTE}/${IOTDB_BRANCH}" || {
        sendEmail 1
        die "git reset failed: ${IOTDB_REMOTE}/${IOTDB_BRANCH}"
    }
    timeout 100s git pull --ff-only "${IOTDB_REMOTE}" "${IOTDB_BRANCH}" || {
        sendEmail 1
        die "git pull failed: ${IOTDB_REMOTE} ${IOTDB_BRANCH}"
    }
}

# 将完整提交哈希截短为数据库使用的提交标识。
shorten_commit_id() {
    local raw_commit="$1"

    printf '%s\n' "${raw_commit}" | cut -c1-"${COMPILE_COMMIT_ID_LENGTH}"
}

# 检查数据库中是否已有指定提交的记录。
commit_exists() {
    local current_commit="$1"
    local result=""

    result="$(mysql_exec "SELECT commit_id FROM ${TABLENAME} WHERE commit_id = $(sql_quote "${current_commit}") LIMIT 1" | sed -n '1p')"
    [ -n "${result}" ]
}

# 将当前提交及编译状态写入提交历史表。
insert_commit_record() {
    local status="$1"
    local insert_sql=""

    insert_sql="INSERT INTO ${TABLENAME} (commit_date_time, commit_id, author, remark)
        VALUES (${commit_date_time}, $(sql_quote "${commit_id}"), $(sql_quote "${author}"), $(sql_quote "${commit_headline}"))"

    mysql_exec "${insert_sql}" >/dev/null || return 1

    if [ -n "${status}" ]; then
        update_existing_status_columns "${commit_id}" "${status}"
    fi
}

# 为已有提交记录补齐缺失的测试状态字段。
update_existing_status_columns() {
    local current_commit="$1"
    local status="$2"
    local column=""

    for column in "${COMPILE_STATUS_COLUMNS[@]}"; do
        [[ "${column}" =~ ^[A-Za-z0-9_]+$ ]] || continue
        precise_column_exists "${TABLENAME}" "${column}" || continue
        mysql_exec "UPDATE ${TABLENAME} SET \`${column}\` = $(sql_quote "${status}") WHERE commit_id = $(sql_quote "${current_commit}") AND \`${column}\` IS NULL" >/dev/null || true
    done
}

# 定位本次 Maven 构建生成的 IoTDB 发布目录。
resolve_distribution_dir() {
    local candidate=""
    local -a candidates=(
        "${IOTDB_PATH}"/distribution/target/timechodb-*-SNAPSHOT-bin/timechodb-*-SNAPSHOT-bin
    )

    for candidate in "${candidates[@]}"; do
        if [ -d "${candidate}" ]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done

    return 1
}

# 将编译产物发布到提交对应的版本目录。
publish_distribution() {
    local source_dir=""
    local target_dir="${REPO_PATH}/${commit_id}/apache-iotdb"
    local properties_file="${target_dir}/conf/iotdb-system.properties"
    local newnasdata_dir="/newnasdata/repository/timecho/${commit_id}/apache-iotdb"

    source_dir="$(resolve_distribution_dir)" || die "missing compiled IoTDB distribution under ${IOTDB_PATH}/distribution/target"

    case "${REPO_PATH}" in
        ""|"/"|"/nasdata"|"/nasdata/repository")
            die "unsafe REPO_PATH: ${REPO_PATH}"
            ;;
    esac

    rm -rf -- "${REPO_PATH:?}/${commit_id}"
    mkdir -p "${target_dir}"
    cp -rf "${source_dir}/." "${target_dir}/"

    if [ -f "${properties_file}" ]; then
        printf '%s\n' "enforce_strong_password=false" >> "${properties_file}"
    fi
    rm -rf -- "${newnasdata_dir}"
    mkdir -p "${newnasdata_dir}"
    cp -rf "${target_dir}/." "${newnasdata_dir}/"
}

# 编译当前已检出的 IoTDB 提交并保存构建日志。
compile_current_commit() {
    local mvn_status=0

    date_time="$(date +%Y%m%d%H%M%S)"
    comp_mvn="$(mvn ${COMPILE_MVN_ARGS} 2>&1)"
    mvn_status=$?
    return "${mvn_status}"
}

# 从 Git 当前提交读取哈希、标题、作者和提交时间。
load_commit_metadata() {
    commit_id="$(shorten_commit_id "$(git log --pretty=format:%H -1)")"
    commit_headline="$(git log --pretty=format:%s -1 | tr -d '"' | tr -d "'")"
    commit_message="$(git log --pretty=format:%B -1)"
    author="$(git log --pretty=format:%an -1)"
    commit_date_time="$(git log --pretty=format:%ai -1 | cut -b 1-19 | sed s/-//g | sed s/://g | sed s/[[:space:]]//g)"
}

# 检查、编译并登记单个提交的构建和测试计划。
process_commit() {
    local target_commit="$1"

    if commit_exists "${target_commit}"; then
        log "commit ${target_commit} already exists"
        return 0
    fi

    cd "${IOTDB_PATH}" || die "failed to cd to ${IOTDB_PATH}"
    timeout 100s git reset --hard "${target_commit}" || die "failed to reset to ${target_commit}"
    load_commit_metadata

    log "commit ${commit_id} is new, start compile"
    if compile_current_commit; then
        log "commit ${commit_id} compile success"
        publish_distribution
        if insert_commit_record ""; then
            PRECISE_TEST_REPO_PATH="${IOTDB_PATH}" apply_precise_test_plan "${commit_id}" "${commit_date_time}" "${author}" "${commit_message}"
            log "commit ${commit_id} test task plan published"
        else
            log "commit_history insert failed, skip precise test plan for ${commit_id}"
        fi
    else
        log "commit ${commit_id} compile failed"
        printf '%s\n' "${comp_mvn}" >> "${INIT_PATH}/compile-error.log"
        if ! insert_commit_record "CError"; then
            log "commit_history insert failed for compile error ${commit_id}"
        fi
        sendEmail 2
    fi
}

# 遍历最近提交窗口并逐个处理新提交。
process_recent_commits() {
    local raw_commit=""
    local target_commit=""
    local -a commit_id_list=()

    mapfile -t commit_id_list < <(git log --pretty=format:%H -n "${COMPILE_COMMIT_WINDOW}" | cut -c1-"${COMPILE_COMMIT_ID_LENGTH}")
    for raw_commit in "${commit_id_list[@]}"; do
        target_commit="$(trim "${raw_commit}")"
        [ -n "${target_commit}" ] || continue
        process_commit "${target_commit}"
    done

    log "checked recent ${COMPILE_COMMIT_WINDOW} commits"
}

# 在配置的周期开启时刷新 Benchmark 仓库副本。
refresh_benchmark_repo_if_needed() {
    local day_of_week=""
    local hour=""
    local bm_repos_path=""

    day_of_week="$(date +%u)"
    hour="$(date +%H)"
    log "day_of_week=${day_of_week}, hour=${hour}"

    if [ "${day_of_week}" -eq 1 ] && [ "${hour}" -eq 01 ]; then
        bm_repos_path="/nasdata/repository/iot-benchmark"
        rm -rf -- "${bm_repos_path}"
        cp -rf "${INIT_PATH}/iot-benchmark" "${bm_repos_path}"
    fi
}

# 删除超过保留期限的运行记录和旧发布目录。
cleanup_old_runtime_records() {
    log "cleanup test runtime records older than 15 days"
    find /nasdata/repository/*/*/ -mtime +15 -type d -name "*" -exec rm -rf {} \;
    rm -rf /root/zk_test/release/*
}

# 按检查间隔探测配置的测试节点并通知不可达地址。
check_ip_reachability_if_due() {
    local ip=""
    local now_epoch=""
    local last_check_epoch=0

    [[ "${IP_CHECK_INTERVAL_SECONDS}" =~ ^[0-9]+$ ]] || die "IP_CHECK_INTERVAL_SECONDS must be a non-negative integer"
    now_epoch="$(date +%s)"
    if [ -f "${IP_CHECK_TIMESTAMP_FILE}" ]; then
        read -r last_check_epoch < "${IP_CHECK_TIMESTAMP_FILE}" || last_check_epoch=0
    fi

    [[ "${last_check_epoch}" =~ ^[0-9]+$ ]] || last_check_epoch=0
    if (( now_epoch - last_check_epoch < IP_CHECK_INTERVAL_SECONDS )); then
        return 0
    fi

    for ip in "${IP_LIST[@]}"; do
        [ -n "${ip}" ] || continue
        if ! ping -c 1 -W 2 "${ip}" >/dev/null 2>&1; then
            log "ip ${ip} is unreachable"
            sendEmail 3
        fi
    done

    printf '%s\n' "${now_epoch}" > "${IP_CHECK_TIMESTAMP_FILE}"
}

# 执行编译轮询、仓库同步、清理和节点巡检主流程。
main() {
    check_password
    ensure_dependencies
    trap restore_test_type_file EXIT
    mark_test_in_progress
    sync_source_repo
    process_recent_commits
    sync_source_repo
    refresh_benchmark_repo_if_needed
    cleanup_old_runtime_records
    check_ip_reachability_if_due
    sleep 300s
    restore_test_type_file
}

main "$@"
