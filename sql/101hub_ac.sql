-- ===========================================================================
-- 101 Hub Anti-Cheat
-- Developed by Black Demon
-- https://github.com/blackdemon101/101hub-fivem-ac
-- Copyright (c) 2026 101 Hub | Licensed under MIT
--
-- Schema for the hardened ban vault.
-- Import with:  mysql -u root -p your_database < sql/101hub_ac.sql
-- ===========================================================================

CREATE TABLE IF NOT EXISTS `101hub_bans` (
    `id`                  INT AUTO_INCREMENT PRIMARY KEY,
    `ban_id`              VARCHAR(32) NOT NULL UNIQUE,
    `license`             VARCHAR(64) NULL,
    `license2`            VARCHAR(64) NULL,
    `discord`             VARCHAR(64) NULL,
    `steam`               VARCHAR(64) NULL,
    `fivem`               VARCHAR(64) NULL,
    `xbl`                 VARCHAR(64) NULL,
    `live`                VARCHAR(64) NULL,
    `ip`                  VARCHAR(45) NULL,
    `player_name`         VARCHAR(64) NULL,
    `tokens`              TEXT NULL,
    `behavioral_fp`       VARCHAR(128) NULL,
    `violation_category`  VARCHAR(128) NOT NULL,
    `confidence_score`    INT NOT NULL DEFAULT 0,
    `evidence_url`        TEXT NULL,
    `ban_reason`          TEXT NOT NULL,
    `ban_date`            TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    `expires_at`          TIMESTAMP NULL,
    `banned_by`           VARCHAR(64) DEFAULT 'AC_AUTO',
    `appeal_status`       ENUM('none','pending','approved','denied') DEFAULT 'none',
    `violation_log`       LONGTEXT NULL,
    INDEX `idx_license` (`license`),
    INDEX `idx_license2` (`license2`),
    INDEX `idx_steam` (`steam`),
    INDEX `idx_tokens` (`tokens`(255)),
    INDEX `idx_behavioral_fp` (`behavioral_fp`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `101hub_sessions` (
    `id`         INT AUTO_INCREMENT PRIMARY KEY,
    `source`     INT NOT NULL,
    `license`    VARCHAR(64) NULL,
    `player_name` VARCHAR(64) NULL,
    `joined_at`  TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    `left_at`    TIMESTAMP NULL,
    `violations` INT DEFAULT 0,
    `max_score`  INT DEFAULT 0
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- Per-player behavioural fingerprint, persisted at disconnect.
--
-- Why this table exists: the connect check runs before a player has produced a
-- single movement sample, so a fresh connection has no fingerprint of its own.
-- Storing the vector from the previous session lets the connect check compare
-- "how this account played last time" against the banned fingerprints, which is
-- the only way an evasion check can work at connect time without guessing.
CREATE TABLE IF NOT EXISTS `101hub_fingerprints` (
    `id`         INT AUTO_INCREMENT PRIMARY KEY,
    `license`    VARCHAR(64) NOT NULL,
    `vector`     VARCHAR(128) NOT NULL,
    `updated_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    UNIQUE KEY `uniq_license` (`license`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
