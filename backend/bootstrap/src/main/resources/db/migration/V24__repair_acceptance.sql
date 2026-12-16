-- Existing waiting orders start the acceptance window at the latest completion.
ALTER TABLE repair_order
    DROP CONSTRAINT repair_order_check1,
    DROP CONSTRAINT repair_order_check2,
    DROP CONSTRAINT repair_order_check3,
    ADD COLUMN dispatcher_note text;

UPDATE repair_order r SET cycle=cycle+1,
    deadline=COALESCE((SELECT max(occurred_at) FROM repair_step s
                       WHERE s.order_id=r.id AND s.action='COMPLETED'),r.reported_at) + INTERVAL '24 hours'
WHERE r.status='AWAITING_ACCEPTANCE';

ALTER TABLE repair_order
    ADD CONSTRAINT repair_deadline_check CHECK ((status='CLOSED') = (deadline IS NULL)),
    ADD CONSTRAINT repair_closed_check CHECK ((status='CLOSED') = (rating IS NOT NULL OR dispatcher_note IS NOT NULL)),
    ADD CONSTRAINT repair_evaluation_check CHECK ((rating IS NULL) = (evaluation IS NULL)),
    ADD CONSTRAINT repair_dispatcher_note_check CHECK (length(trim(dispatcher_note)) BETWEEN 1 AND 500);

-- A dispatcher's inspection note and the reporter's score have different authors.
ALTER TABLE repair_command
    DROP CONSTRAINT repair_command_check,
    ADD CONSTRAINT repair_command_accept_check CHECK (
        (rating IS NULL OR operation='ACCEPT') AND
        (operation<>'ACCEPT' OR rating IS NOT NULL OR length(trim(evaluation)) BETWEEN 1 AND 500));

ALTER TABLE repair_escalation
    DROP CONSTRAINT repair_escalation_phase_check,
    ADD CONSTRAINT repair_escalation_phase_check CHECK (phase IN ('RESPONSE','RESOLUTION','ACCEPTANCE'));
