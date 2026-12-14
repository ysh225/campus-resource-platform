-- Durable delivery state for cross-service repair commands.
ALTER TABLE repair_command
    ADD COLUMN status text NOT NULL DEFAULT 'PENDING',
    ADD COLUMN attempt_count integer NOT NULL DEFAULT 0,
    ADD COLUMN first_attempt_at timestamptz,
    ADD COLUMN last_attempt_at timestamptz,
    ADD COLUMN last_http_status integer,
    ADD COLUMN last_error_code varchar(80),
    ADD COLUMN ever_uncertain boolean NOT NULL DEFAULT false,
    ADD COLUMN review_since timestamptz;

-- An old unfinished command has no proof that no external side effect occurred.
UPDATE repair_command
SET status = CASE WHEN completed_at IS NULL THEN 'UNCERTAIN' ELSE 'SUCCEEDED' END,
    ever_uncertain = completed_at IS NULL,
    last_error_code = CASE WHEN completed_at IS NULL THEN 'LEGACY_OUTCOME_UNKNOWN' ELSE NULL END
WHERE status = 'PENDING';

-- The V22 trigger keeps an emergency rollback to the old M3 binary writable.
CREATE FUNCTION repair_command_complete_sync()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.completed_at IS NOT NULL THEN
        NEW.status := 'SUCCEEDED';
        NEW.review_since := NULL;
        NEW.last_error_code := NULL;
    END IF;
    RETURN NEW;
END
$$;

CREATE TRIGGER repair_command_complete_sync
BEFORE INSERT OR UPDATE ON repair_command
FOR EACH ROW EXECUTE FUNCTION repair_command_complete_sync();

ALTER TABLE repair_command
    ADD CONSTRAINT repair_command_status_check CHECK (
        status IN ('PENDING','RETRYABLE','UNCERTAIN','SUCCEEDED','REJECTED','NEEDS_REVIEW')
    ),
    ADD CONSTRAINT repair_command_attempt_count_check CHECK (attempt_count >= 0),
    ADD CONSTRAINT repair_command_success_check CHECK (
        (status = 'SUCCEEDED') = (completed_at IS NOT NULL)
    ),
    ADD CONSTRAINT repair_command_http_status_check CHECK (
        last_http_status IS NULL OR last_http_status BETWEEN 100 AND 599
    );

DROP INDEX repair_command_ready;
CREATE INDEX repair_command_ready
    ON repair_command(retry_at, order_id)
    WHERE completed_at IS NULL
      AND status IN ('PENDING','RETRYABLE','UNCERTAIN');
