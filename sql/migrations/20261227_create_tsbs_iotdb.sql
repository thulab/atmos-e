-- Add the TSBS IoTDB task status and phase-level result table.
-- Safe to run more than once.

SET @table_name = 'commit_history';
SET @column_name = 'tsbs_iotdb';

SELECT IF(
    EXISTS(
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = DATABASE()
          AND table_name = @table_name
          AND column_name = @column_name
    ),
    'SELECT 1',
    CONCAT(
        'ALTER TABLE `', @table_name,
        '` ADD COLUMN `', @column_name, '` VARCHAR(32) DEFAULT NULL'
    )
) INTO @ddl;
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

CREATE TABLE IF NOT EXISTS `test_result_tsbs_iotdb` (
    `id` BIGINT NOT NULL AUTO_INCREMENT,
    `commit_date_time` BIGINT DEFAULT NULL,
    `test_date_time` BIGINT DEFAULT NULL,
    `commit_id` VARCHAR(64) DEFAULT NULL,
    `author` VARCHAR(128) DEFAULT NULL,
    `case_id` VARCHAR(256) DEFAULT NULL,
    `sql_dialect` VARCHAR(16) DEFAULT NULL,
    `use_case` VARCHAR(32) DEFAULT NULL,
    `timestamp_precision` VARCHAR(8) DEFAULT NULL,
    `scale` INT DEFAULT NULL,
    `seed` BIGINT DEFAULT NULL,
    `timestamp_start` VARCHAR(64) DEFAULT NULL,
    `timestamp_end` VARCHAR(64) DEFAULT NULL,
    `log_interval` VARCHAR(32) DEFAULT NULL,
    `database_host` VARCHAR(255) DEFAULT NULL,
    `database_port` INT DEFAULT NULL,
    `database_name` VARCHAR(128) DEFAULT NULL,
    `phase` VARCHAR(32) DEFAULT NULL,
    `query_type` VARCHAR(128) DEFAULT NULL,
    `workers` INT DEFAULT NULL,
    `query_count` INT DEFAULT NULL,
    `metrics_total` BIGINT DEFAULT NULL,
    `rows_total` BIGINT DEFAULT NULL,
    `metrics_per_second` DOUBLE DEFAULT NULL,
    `rows_per_second` DOUBLE DEFAULT NULL,
    `query_rate` DOUBLE DEFAULT NULL,
    `min_ms` DOUBLE DEFAULT NULL,
    `p50_ms` DOUBLE DEFAULT NULL,
    `p95_ms` DOUBLE DEFAULT NULL,
    `p99_ms` DOUBLE DEFAULT NULL,
    `max_ms` DOUBLE DEFAULT NULL,
    `duration_ms` BIGINT DEFAULT NULL,
    `start_time` DATETIME DEFAULT NULL,
    `end_time` DATETIME DEFAULT NULL,
    `status` VARCHAR(32) DEFAULT NULL,
    `exit_code` INT DEFAULT NULL,
    `package_path` VARCHAR(1024) DEFAULT NULL,
    `instance_path` VARCHAR(1024) DEFAULT NULL,
    `log_path` VARCHAR(1024) DEFAULT NULL,
    `summary_json` LONGTEXT DEFAULT NULL,
    `remark` TEXT DEFAULT NULL,
    PRIMARY KEY (`id`),
    KEY `idx_tsbs_iotdb_commit` (`commit_date_time`, `commit_id`),
    KEY `idx_tsbs_iotdb_run` (`test_date_time`),
    KEY `idx_tsbs_iotdb_phase` (`phase`, `query_type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
