-- Separate retry budgets from monotonic execution fencing and add bounded leases.
ALTER TABLE repair_command
    ADD COLUMN fencing_token bigint NOT NULL DEFAULT 0,
    ADD COLUMN lease_until timestamptz;

UPDATE repair_command
SET fencing_token = attempt_count
WHERE fencing_token = 0 AND attempt_count > 0;

ALTER TABLE repair_command
    ADD CONSTRAINT repair_command_fencing_token_check CHECK (fencing_token >= 0);

-- Terminal command states must not be selected by an old M3 worker that only knows retry_at.
UPDATE repair_command
SET retry_at = TIMESTAMPTZ '9999-12-31 23:59:59+00'
WHERE completed_at IS NULL
  AND status IN ('NEEDS_REVIEW','REJECTED');

-- Normalize rows that already escaped the bounded recovery budget under V22.
UPDATE repair_command
SET status = 'NEEDS_REVIEW',
    lease_until = NULL,
    retry_at = TIMESTAMPTZ '9999-12-31 23:59:59+00',
    last_error_code = 'RETRY_EXHAUSTED',
    review_since = COALESCE(review_since, clock_timestamp())
WHERE completed_at IS NULL
  AND status IN ('PENDING','RETRYABLE','UNCERTAIN')
  AND (
      attempt_count >= 20
      OR (first_attempt_at IS NOT NULL
          AND first_attempt_at + INTERVAL '15 minutes' <= clock_timestamp())
      OR (first_attempt_at IS NOT NULL
          AND status IN ('RETRYABLE','UNCERTAIN')
          AND retry_at >= first_attempt_at + INTERVAL '15 minutes')
  );

-- Old M3 completion writes remain compatible for non-terminal commands only.
-- Terminal commands require explicit review/requeue before they can complete.
CREATE OR REPLACE FUNCTION repair_command_complete_sync()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'UPDATE'
       AND NEW.completed_at IS NOT NULL
       AND OLD.completed_at IS NULL
       AND OLD.status IN ('NEEDS_REVIEW','REJECTED') THEN
        RAISE EXCEPTION 'terminal repair command requires explicit review';
    END IF;
    IF NEW.completed_at IS NOT NULL THEN
        NEW.status := 'SUCCEEDED';
        NEW.review_since := NULL;
        NEW.last_error_code := NULL;
        NEW.lease_until := NULL;
    END IF;
    RETURN NEW;
END
$$;
