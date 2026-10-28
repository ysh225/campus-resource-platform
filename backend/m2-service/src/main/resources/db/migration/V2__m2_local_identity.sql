CREATE TABLE m2_local_user (
    id VARCHAR(64) PRIMARY KEY,
    username VARCHAR(64) NOT NULL UNIQUE,
    password_hash VARCHAR(100) NOT NULL,
    display_name VARCHAR(100) NOT NULL,
    department_id VARCHAR(64) NOT NULL,
    enabled BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE m2_local_permission (
    user_id VARCHAR(64) NOT NULL,
    permission VARCHAR(64) NOT NULL,
    PRIMARY KEY (user_id, permission),
    FOREIGN KEY (user_id) REFERENCES m2_local_user(id)
);

CREATE TABLE m2_local_approval_scope (
    user_id VARCHAR(64) NOT NULL,
    department_id VARCHAR(64) NOT NULL,
    PRIMARY KEY (user_id, department_id),
    FOREIGN KEY (user_id) REFERENCES m2_local_user(id)
);

CREATE TABLE m2_local_session (
    token_hash CHAR(64) PRIMARY KEY,
    user_id VARCHAR(64) NOT NULL,
    created_at TIMESTAMP(6) NOT NULL,
    expires_at TIMESTAMP(6) NOT NULL,
    FOREIGN KEY (user_id) REFERENCES m2_local_user(id)
);
CREATE INDEX idx_m2_session_expiry ON m2_local_session(expires_at);
CREATE INDEX idx_m2_session_user ON m2_local_session(user_id);
