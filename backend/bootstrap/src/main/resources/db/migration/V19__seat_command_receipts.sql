-- Copy the readable source numbers into the seat service's own projections.
ALTER TABLE seat_room_hold ADD COLUMN reference text;
ALTER TABLE seat_repair_block ADD COLUMN reference text;
UPDATE seat_room_hold h SET reference = a.reference FROM room_application a WHERE a.id = h.application_id;
UPDATE seat_repair_block b SET reference = t.reference FROM repair_order t WHERE t.id = b.ticket_id;

-- A decision about one approval attempt must survive a lost HTTP response, including a conflict.
CREATE TABLE seat_hold_attempt (
    attempt_id uuid PRIMARY KEY,
    application_id uuid NOT NULL,
    room_id text NOT NULL REFERENCES seat_room(id) ON DELETE CASCADE,
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    applicant_department text,
    reference text NOT NULL,
    deadline timestamptz NOT NULL,
    rejection text
);
-- An early release fences delayed commands, even when the hold/block does not yet exist.
CREATE TABLE seat_cancelled_source (
    kind text NOT NULL CHECK (kind IN ('APPLICATION','REPAIR')),
    source_id uuid NOT NULL,
    room_id text NOT NULL REFERENCES seat_room(id) ON DELETE CASCADE,
    PRIMARY KEY(kind,source_id)
);
CREATE TABLE seat_repair_affected_application (
    ticket_id uuid NOT NULL REFERENCES seat_repair_block(ticket_id) ON DELETE CASCADE,
    application_id uuid NOT NULL,
    PRIMARY KEY(ticket_id,application_id)
);
INSERT INTO seat_repair_affected_application(ticket_id,application_id)
SELECT b.ticket_id,h.application_id FROM seat_repair_block b JOIN seat_room_hold h ON h.room_id=b.room_id
WHERE h.registered_at<=b.blocked_at AND h.ends_at>b.blocked_at
  AND (h.released_at IS NULL OR h.released_at>b.blocked_at);
