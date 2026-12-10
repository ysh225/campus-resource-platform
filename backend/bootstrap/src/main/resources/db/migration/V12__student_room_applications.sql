CREATE OR REPLACE VIEW identity_effective_permission AS
    SELECT g.username, p.permission, g.scope, g.scope_value
    FROM access_grant g JOIN access_role_permission p ON p.role_name = g.role_name
    UNION ALL
    SELECT a.username, student.permission, 'ALL', ''
    FROM identity_account a
    CROSS JOIN (VALUES ('SEAT_BOOK'), ('ROOM_APPLY')) AS student(permission)
    WHERE a.role = 'STUDENT'
    UNION ALL
    SELECT m.username, 'ROOM_MANAGE', 'ROOM', m.room_id FROM seat_room_manager m
    JOIN identity_account a ON a.username = m.username WHERE a.role = 'ROOM_ADMIN';
