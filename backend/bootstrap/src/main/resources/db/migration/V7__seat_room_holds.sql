CREATE TABLE seat_room_hold (
    application_id uuid PRIMARY KEY,
    room_id text NOT NULL REFERENCES seat_room(id),
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL CHECK (ends_at > starts_at),
    registered_at timestamptz NOT NULL,
    released_at timestamptz
);
CREATE INDEX seat_room_hold_active ON seat_room_hold(room_id, starts_at, ends_at)
    WHERE released_at IS NULL;
