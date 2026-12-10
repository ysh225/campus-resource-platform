-- A venue decision is durable before M2 sends its first command to M1.
ALTER TABLE room_application
    ADD COLUMN allocation_attempt uuid,
    ADD COLUMN allocation_actor text,
    ADD COLUMN allocation_reason text,
    ADD COLUMN allocation_department text,
    ADD COLUMN allocation_retry_at timestamptz,
    ADD CONSTRAINT room_application_allocation_intent CHECK (
        (allocation_attempt IS NULL AND allocation_actor IS NULL AND allocation_reason IS NULL
            AND allocation_department IS NULL AND allocation_retry_at IS NULL)
        OR (allocation_attempt IS NOT NULL AND status='VENUE_PENDING' AND allocation_actor IS NOT NULL
            AND allocation_reason IS NOT NULL AND allocation_department IS NOT NULL AND allocation_retry_at IS NOT NULL)
    );
CREATE INDEX room_application_allocation_recovery ON room_application(allocation_retry_at,id)
    WHERE allocation_attempt IS NOT NULL;
