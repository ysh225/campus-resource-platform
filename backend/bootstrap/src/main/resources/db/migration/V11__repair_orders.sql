CREATE TABLE repair_order (
    id uuid PRIMARY KEY,
    room_id text NOT NULL REFERENCES seat_room(id),
    room_name text NOT NULL,
    reporter varchar(80) NOT NULL REFERENCES identity_account(username),
    technician varchar(80) REFERENCES identity_account(username),
    description text NOT NULL CHECK (length(trim(description)) BETWEEN 1 AND 500),
    status text NOT NULL CHECK (status IN ('REPORTED','ASSIGNED','IN_PROGRESS','AWAITING_ACCEPTANCE','CLOSED')),
    reported_at timestamptz NOT NULL,
    deadline timestamptz,
    cycle integer NOT NULL DEFAULT 0 CHECK (cycle >= 0),
    rating smallint CHECK (rating BETWEEN 1 AND 5),
    evaluation text,
    CHECK ((status = 'REPORTED') = (technician IS NULL)),
    CHECK ((status IN ('REPORTED','ASSIGNED','IN_PROGRESS')) = (deadline IS NOT NULL)),
    CHECK ((status = 'CLOSED') = (rating IS NOT NULL)),
    CHECK ((status = 'CLOSED') = (evaluation IS NOT NULL))
);
CREATE INDEX repair_due ON repair_order(deadline) WHERE deadline IS NOT NULL;
CREATE INDEX repair_reporter ON repair_order(reporter, reported_at DESC);
CREATE INDEX repair_technician ON repair_order(technician, reported_at DESC);

CREATE TABLE repair_step (
    seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id uuid NOT NULL REFERENCES repair_order(id),
    action text NOT NULL,
    actor text NOT NULL,
    occurred_at timestamptz NOT NULL,
    note text NOT NULL
);
CREATE INDEX repair_step_order ON repair_step(order_id, seq);

CREATE TABLE repair_escalation (
    order_id uuid NOT NULL REFERENCES repair_order(id),
    cycle integer NOT NULL,
    phase text NOT NULL CHECK (phase IN ('RESPONSE','RESOLUTION')),
    deadline timestamptz NOT NULL,
    notified_at timestamptz,
    PRIMARY KEY (order_id, cycle)
);
CREATE INDEX repair_escalation_unrouted ON repair_escalation(order_id) WHERE notified_at IS NULL;
