CREATE TABLE m2_approval_policy (
    id VARCHAR(64) PRIMARY KEY,
    department_id VARCHAR(64) NOT NULL,
    version INT NOT NULL CHECK (version > 0),
    name VARCHAR(128) NOT NULL,
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    total_timeout_minutes INT NOT NULL CHECK (total_timeout_minutes BETWEEN 1 AND 525600),
    approval_cutoff_minutes INT NOT NULL CHECK (approval_cutoff_minutes BETWEEN 0 AND 525600),
    UNIQUE (department_id, version)
);
CREATE TABLE m2_approval_policy_step (
    policy_id VARCHAR(64) NOT NULL,
    step_number INT NOT NULL CHECK (step_number BETWEEN 1 AND 10),
    name VARCHAR(128) NOT NULL,
    approver_id VARCHAR(64) NOT NULL,
    timeout_minutes INT NOT NULL CHECK (timeout_minutes BETWEEN 1 AND 525600),
    PRIMARY KEY (policy_id, step_number),
    UNIQUE (policy_id, approver_id),
    FOREIGN KEY (policy_id) REFERENCES m2_approval_policy(id)
);
CREATE TABLE m2_approval_route (
    department_id VARCHAR(64) PRIMARY KEY,
    policy_id VARCHAR(64) NOT NULL,
    FOREIGN KEY (policy_id) REFERENCES m2_approval_policy(id)
);

CREATE TABLE m2_application (
    id VARCHAR(64) PRIMARY KEY,
    applicant_id VARCHAR(64) NOT NULL,
    applicant_name VARCHAR(100) NOT NULL,
    applicant_department_id VARCHAR(64) NOT NULL,
    room_id VARCHAR(64) NOT NULL,
    room_department_id VARCHAR(64) NOT NULL,
    start_time_utc DATETIME(6) NOT NULL,
    end_time_utc DATETIME(6) NOT NULL,
    attendee_count INT NOT NULL CHECK (attendee_count BETWEEN 1 AND 10000),
    purpose VARCHAR(1000) NOT NULL,
    status VARCHAR(32) NOT NULL CHECK (status IN ('PENDING_APPROVAL','APPROVED','REJECTED','CANCELLED','EXPIRED')),
    current_step INT,
    approval_deadline_utc DATETIME(6) NOT NULL,
    created_at_utc DATETIME(6) NOT NULL,
    version BIGINT NOT NULL DEFAULT 0,
    policy_id VARCHAR(64) NOT NULL,
    policy_version INT NOT NULL,
    idempotency_key_hash CHAR(64) NOT NULL,
    request_hash CHAR(64) NOT NULL,
    submission_snapshot TEXT NOT NULL,
    UNIQUE (applicant_id, idempotency_key_hash),
    CHECK (start_time_utc < end_time_utc),
    CHECK (created_at_utc < approval_deadline_utc),
    CHECK (approval_deadline_utc <= start_time_utc),
    CHECK ((status = 'PENDING_APPROVAL' AND current_step IS NOT NULL AND current_step BETWEEN 1 AND 10)
        OR (status <> 'PENDING_APPROVAL' AND current_step IS NULL))
);
CREATE INDEX idx_m2_application_applicant ON m2_application(applicant_id, created_at_utc);
CREATE INDEX idx_m2_application_expiry ON m2_application(status, approval_deadline_utc);
CREATE INDEX idx_m2_application_room ON m2_application(room_id, start_time_utc, end_time_utc);

CREATE TABLE m2_application_stage (
    application_id VARCHAR(64) NOT NULL,
    step_number INT NOT NULL CHECK (step_number BETWEEN 1 AND 10),
    name VARCHAR(128) NOT NULL,
    approver_id VARCHAR(64) NOT NULL,
    approver_name VARCHAR(100) NOT NULL,
    timeout_minutes INT NOT NULL CHECK (timeout_minutes BETWEEN 1 AND 525600),
    status VARCHAR(16) NOT NULL CHECK (status IN ('WAITING','PENDING','APPROVED','REJECTED','SKIPPED')),
    deadline_utc DATETIME(6),
    version BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (application_id, step_number),
    FOREIGN KEY (application_id) REFERENCES m2_application(id),
    CHECK (status <> 'PENDING' OR deadline_utc IS NOT NULL)
);
CREATE INDEX idx_m2_stage_inbox ON m2_application_stage(approver_id, status);
