CREATE TABLE room_application (
    id uuid PRIMARY KEY,
    room_id text NOT NULL REFERENCES seat_room(id),
    room_name text NOT NULL,
    applicant varchar(80) NOT NULL REFERENCES identity_account(username),
    department text NOT NULL,
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL CHECK (ends_at>starts_at),
    purpose text NOT NULL,
    submitted_at timestamptz NOT NULL,
    deadline timestamptz NOT NULL CHECK (deadline<=starts_at),
    status text NOT NULL CHECK(status IN ('DEPT_PENDING','VENUE_PENDING','APPROVED','REJECTED','EXPIRED')),
    reason text NOT NULL DEFAULT ''
);
CREATE INDEX room_application_deadline ON room_application(deadline)
    WHERE status IN ('DEPT_PENDING','VENUE_PENDING');
CREATE INDEX room_application_owner ON room_application(applicant,submitted_at DESC);
CREATE TABLE room_application_step (
    seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    application_id uuid NOT NULL REFERENCES room_application(id),
    action text NOT NULL,
    actor text NOT NULL,
    occurred_at timestamptz NOT NULL,
    reason text NOT NULL,
    UNIQUE(application_id, action)
);
