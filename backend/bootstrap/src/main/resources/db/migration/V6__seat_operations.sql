ALTER TABLE seat_room ADD COLUMN weekdays integer NOT NULL DEFAULT 127 CHECK (weekdays BETWEEN 1 AND 127);
ALTER TABLE seat_room ADD COLUMN retired boolean NOT NULL DEFAULT false;
ALTER TABLE seat_catalog ADD COLUMN retired boolean NOT NULL DEFAULT false;
ALTER TABLE seat_reservation ADD COLUMN prior_reminded_at timestamptz;
ALTER TABLE seat_reservation ADD COLUMN late_reminded_at timestamptz;
ALTER TABLE seat_reservation ADD COLUMN missed_at timestamptz;
ALTER TABLE seat_reservation ADD CONSTRAINT seat_one_attendance_outcome CHECK (checked_in_at IS NULL OR missed_at IS NULL);
CREATE INDEX seat_pending_deadline ON seat_reservation(starts_at) WHERE missed_at IS NULL AND checked_in_at IS NULL;
CREATE TABLE seat_settings (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    max_hours integer CHECK (max_hours BETWEEN 1 AND 24)
);
INSERT INTO seat_settings(singleton) VALUES (true);
