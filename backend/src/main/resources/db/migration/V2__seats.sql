CREATE TABLE seat_room (
    id text PRIMARY KEY,
    name text NOT NULL,
    department text,
    open_hour smallint NOT NULL CHECK (open_hour BETWEEN 0 AND 23),
    close_hour smallint NOT NULL CHECK (close_hour BETWEEN 1 AND 24 AND close_hour > open_hour),
    enabled boolean NOT NULL DEFAULT true
);

CREATE TABLE seat_catalog (
    id text PRIMARY KEY,
    room_id text NOT NULL REFERENCES seat_room(id),
    label text NOT NULL,
    outlet text NOT NULL CHECK (outlet IN ('FIXED', 'RAIL', 'NONE')),
    enabled boolean NOT NULL DEFAULT true,
    UNIQUE (room_id, label)
);

CREATE TABLE seat_room_manager (
    room_id text NOT NULL REFERENCES seat_room(id),
    username text NOT NULL REFERENCES identity_account(username),
    PRIMARY KEY (room_id, username)
);

CREATE TABLE seat_reservation (
    id uuid PRIMARY KEY,
    seat_id text NOT NULL REFERENCES seat_catalog(id),
    username text NOT NULL REFERENCES identity_account(username),
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL CHECK (ends_at > starts_at),
    created_at timestamptz NOT NULL,
    checked_in_at timestamptz
);

CREATE INDEX seat_reservation_slot ON seat_reservation(seat_id, starts_at, ends_at);
CREATE INDEX seat_reservation_owner ON seat_reservation(username, created_at DESC);

CREATE TABLE seat_room_code (
    room_id text NOT NULL REFERENCES seat_room(id),
    day date NOT NULL,
    code text NOT NULL UNIQUE,
    PRIMARY KEY (room_id, day)
);
