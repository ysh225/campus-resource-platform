-- Retain the last known address for ticket owners while the live directory is unavailable.
ALTER TABLE repair_order ADD COLUMN building text, ADD COLUMN floor integer, ADD COLUMN room_number text;
UPDATE repair_order t SET building=r.building, floor=r.floor, room_number=r.room_number
FROM seat_room r WHERE r.id=t.room_id;

CREATE TABLE repair_command (
    order_id uuid NOT NULL REFERENCES repair_order(id),
    operation text NOT NULL CHECK (operation IN ('START','ACCEPT','NOTIFY')),
    actor text NOT NULL,
    requested_at timestamptz NOT NULL,
    rating smallint,
    evaluation text,
    application_ids uuid[] NOT NULL DEFAULT '{}',
    completed_at timestamptz,
    retry_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (order_id, operation),
    CHECK ((operation='ACCEPT') = (rating IS NOT NULL)),
    CHECK ((operation='ACCEPT') = (evaluation IS NOT NULL)),
    CHECK (rating BETWEEN 1 AND 5)
);
CREATE INDEX repair_command_ready ON repair_command(retry_at,order_id) WHERE completed_at IS NULL;
