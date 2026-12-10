\getenv role SERVICE_ROLE
\getenv password SERVICE_PASSWORD
BEGIN;
SELECT pg_advisory_xact_lock(328521207);
SELECT format('CREATE ROLE %I LOGIN', :'role') WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname=:'role') \gexec
SELECT format('ALTER ROLE %I PASSWORD %L', :'role', :'password') \gexec
GRANT USAGE ON SCHEMA public TO :"role";
GRANT SELECT ON identity_effective_permission TO :"role";
GRANT SELECT (username, display_name, role, department) ON identity_account TO :"role";
GRANT INSERT ON audit_event, notification_outbox TO :"role";
GRANT SELECT (business_key, username) ON notification_outbox TO :"role";
GRANT SELECT, INSERT, UPDATE, DELETE ON spring_session, spring_session_attributes TO :"role";

-- Business tables and their owned sequences use a stable domain prefix.
SELECT format('GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE %I TO %I', tablename, :'role')
FROM pg_tables WHERE schemaname='public' AND CASE :'role'
    WHEN 'campus_seat' THEN starts_with(tablename,'seat_')
    WHEN 'campus_approval' THEN starts_with(tablename,'room_application')
    WHEN 'campus_repair' THEN starts_with(tablename,'repair_')
    WHEN 'campus_platform' THEN starts_with(tablename,'access_') OR starts_with(tablename,'notification_')
    ELSE false END \gexec
SELECT format('GRANT USAGE ON SEQUENCE %I TO %I', sequencename, :'role') FROM pg_sequences
WHERE schemaname='public' AND (
    starts_with(sequencename, 'notification_outbox_') OR starts_with(sequencename, 'audit_event_')
    OR (:'role'='campus_seat' AND starts_with(sequencename,'seat_'))
    OR (:'role'='campus_approval' AND starts_with(sequencename,'room_application'))
    OR (:'role'='campus_repair' AND starts_with(sequencename,'repair_'))
    OR (:'role'='campus_platform' AND starts_with(sequencename,'access_'))) \gexec
SELECT 'GRANT SELECT ON identity_account, seat_room, seat_catalog, campus_business_reference, audit_event TO campus_platform'
WHERE :'role'='campus_platform' \gexec
COMMIT;
