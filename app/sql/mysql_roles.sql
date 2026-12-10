-- REFERENCE copy of what infra/modules/database/files/mysql-startup.sh runs on the
-- MySQL primary at boot (passwords come from Secret Manager, never from this file).
-- Variant: password_min_length = 14, password_require_symbol = yes.

-- Server-side password policy (installed without binlog so the replica does not replay it):
SET SESSION sql_log_bin = 0;
INSTALL COMPONENT 'file://component_validate_password';
SET SESSION sql_log_bin = 1;
SET PERSIST validate_password.length = 14;
SET PERSIST validate_password.policy = 'MEDIUM';            -- upper + lower + digit + special
SET PERSIST validate_password.special_char_count = 1;       -- symbol required
SET PERSIST validate_password.check_user_name = ON;

CREATE DATABASE IF NOT EXISTS canteen CHARACTER SET utf8mb4;

-- Table created by the DBA, so app_rw needs no DDL rights at all.
CREATE TABLE IF NOT EXISTS canteen.items (
  id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  title VARCHAR(200) NOT NULL,
  description TEXT NOT NULL,
  created_at DATETIME NOT NULL,
  attachment_key VARCHAR(300) NULL,
  attachment_name VARCHAR(200) NULL,
  attachment_type VARCHAR(100) NULL
) ENGINE=InnoDB;

-- admin: schema owner, only on the DB host itself (IAP SSH), never used by the app
CREATE USER 'admin'@'localhost' IDENTIFIED BY '<from Secret Manager>';
GRANT ALL PRIVILEGES ON canteen.* TO 'admin'@'localhost';

-- app_rw: DML only, only from the GKE Pod range 10.55.64.0/18
CREATE USER 'app_rw'@'10.55.64.0/255.255.192.0' IDENTIFIED BY '<from Secret Manager>' WITH MAX_USER_CONNECTIONS 140;
GRANT SELECT, INSERT, UPDATE, DELETE ON canteen.* TO 'app_rw'@'10.55.64.0/255.255.192.0';
--   denied: DROP TABLE items  -> ERROR 1142 (DROP command denied)

-- app_ro: read-only
CREATE USER 'app_ro'@'10.55.64.0/255.255.192.0' IDENTIFIED BY '<from Secret Manager>' WITH MAX_USER_CONNECTIONS 10;
GRANT SELECT ON canteen.* TO 'app_ro'@'10.55.64.0/255.255.192.0';
--   denied: INSERT INTO items ... -> ERROR 1142 (INSERT command denied)

-- repl: replication only, only from the DB subnet, TLS required
CREATE USER 'repl'@'10.55.8.0/255.255.255.0' IDENTIFIED BY '<from Secret Manager>' REQUIRE SSL;
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'10.55.8.0/255.255.255.0';

-- backup: OS user "backup" via auth_socket (no password exists), read-only dump rights
CREATE USER 'backup'@'localhost' IDENTIFIED WITH auth_socket;
GRANT SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT ON canteen.* TO 'backup'@'localhost';
