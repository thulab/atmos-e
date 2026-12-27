#!/usr/bin/env bash

# Persist one TSBS generation, load, or query phase to MySQL.

result_sql_number() {
    local value="${1:-}"

    if [[ "${value}" =~ ^-?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$ ]]; then
        printf '%s' "${value}"
    else
        printf 'NULL'
    fi
}

result_write_tsbs_iotdb() {
    local insert_sql=""
    local -a values=(
        "${commit_date_time}"
        "${test_date_time}"
        "$(sql_quote "${commit_id}")"
        "$(sql_quote "${author}")"
        "$(sql_quote "${CASE_ID:-model=${SQL_DIALECT}__workload=${USE_CASE}__precision=${TIMESTAMP_PRECISION}}")"
        "$(sql_quote "${SQL_DIALECT}")"
        "$(sql_quote "${USE_CASE}")"
        "$(sql_quote "${TIMESTAMP_PRECISION}")"
        "${SCALE}"
        "${SEED}"
        "$(sql_quote "${TS_START}")"
        "$(sql_quote "${TS_END}")"
        "$(sql_quote "${LOG_INTERVAL}")"
        "$(sql_quote "${DATABASE_HOST}")"
        "${DATABASE_PORT}"
        "$(sql_quote "${DATABASE_NAME}")"
        "$(sql_quote "${result_phase}")"
        "$(sql_maybe_quote "${result_query_type:-}")"
        "${NUM_WORKERS}"
        "$(result_sql_number "${result_query_count:-}")"
        "$(result_sql_number "${result_metrics_total:-}")"
        "$(result_sql_number "${result_rows_total:-}")"
        "$(result_sql_number "${result_metrics_per_second:-}")"
        "$(result_sql_number "${result_rows_per_second:-}")"
        "$(result_sql_number "${result_query_rate:-}")"
        "$(result_sql_number "${result_min_ms:-}")"
        "$(result_sql_number "${result_p50_ms:-}")"
        "$(result_sql_number "${result_p95_ms:-}")"
        "$(result_sql_number "${result_p99_ms:-}")"
        "$(result_sql_number "${result_max_ms:-}")"
        "$(result_sql_number "${result_duration_ms:-}")"
        "$(sql_maybe_quote "${result_start_time:-}")"
        "$(sql_maybe_quote "${result_end_time:-}")"
        "$(sql_quote "${result_status:-unknown}")"
        "${result_exit_code:-0}"
        "$(sql_maybe_quote "${package_file:-}")"
        "$(sql_maybe_quote "${instance_dir:-}")"
        "$(sql_maybe_quote "${result_log_path:-}")"
        "$(sql_maybe_quote "${result_summary_json:-}")"
        "$(sql_maybe_quote "${result_remark:-}")"
    )

    printf -v insert_sql 'INSERT INTO test_result_tsbs_iotdb (
    commit_date_time, test_date_time, commit_id, author, case_id,
    sql_dialect, use_case, timestamp_precision, scale, seed,
    timestamp_start, timestamp_end, log_interval, database_host,
    database_port, database_name, phase, query_type, workers, query_count,
    metrics_total, rows_total, metrics_per_second, rows_per_second,
    query_rate, min_ms, p50_ms, p95_ms, p99_ms, max_ms, duration_ms,
    start_time, end_time, status, exit_code, package_path, instance_path,
    log_path, summary_json, remark
) VALUES (
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s,
    %s, %s, %s, %s, %s
)' "${values[@]}"
    mysql_exec "${insert_sql}"
}
