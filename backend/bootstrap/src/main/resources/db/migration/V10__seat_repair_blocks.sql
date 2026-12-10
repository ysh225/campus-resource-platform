CREATE TABLE seat_repair_block (
    ticket_id uuid PRIMARY KEY,
    room_id text NOT NULL REFERENCES seat_room(id),
    blocked_at timestamptz NOT NULL,
    released_at timestamptz
);
CREATE INDEX seat_repair_block_active ON seat_repair_block(room_id) WHERE released_at IS NULL;

ALTER TABLE seat_reservation
    ADD COLUMN repair_ticket uuid REFERENCES seat_repair_block(ticket_id),
    ADD COLUMN repair_cancelled_at timestamptz,
    ADD CONSTRAINT seat_repair_outcome CHECK (
        (repair_ticket IS NULL) = (repair_cancelled_at IS NULL)
        AND (repair_ticket IS NULL OR (checked_in_at IS NULL AND missed_at IS NULL))
    );
DROP INDEX seat_pending_deadline;
CREATE INDEX seat_pending_deadline ON seat_reservation(starts_at)
    WHERE missed_at IS NULL AND checked_in_at IS NULL AND repair_ticket IS NULL;
