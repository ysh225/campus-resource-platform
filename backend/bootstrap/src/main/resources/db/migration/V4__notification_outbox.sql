CREATE TABLE notification_contact (
    username varchar(80) PRIMARY KEY REFERENCES identity_account(username),
    email text NOT NULL CHECK (length(trim(email)) > 0)
);
CREATE TABLE notification_outbox (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    business_key text NOT NULL,
    username varchar(80) NOT NULL REFERENCES identity_account(username),
    subject text NOT NULL, body text NOT NULL,
    status text NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING','SENT','FAILED')),
    attempts integer NOT NULL DEFAULT 0,
    next_attempt timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz, last_error text,
    UNIQUE (business_key,username)
);
CREATE INDEX notification_due ON notification_outbox(next_attempt,id) WHERE status='PENDING';
