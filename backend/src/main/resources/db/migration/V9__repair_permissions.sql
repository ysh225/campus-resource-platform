INSERT INTO access_role (name, builtin) VALUES ('物业调度', true), ('维修人员', true);
INSERT INTO access_role_permission (role_name, permission)
VALUES ('物业调度', 'REPAIR_DISPATCH'), ('维修人员', 'REPAIR_WORK');

CREATE VIEW identity_effective_permission AS
    SELECT g.username, p.permission, g.scope, g.scope_value
    FROM access_grant g JOIN access_role_permission p ON p.role_name = g.role_name
    UNION ALL
    SELECT username, 'SEAT_BOOK', 'ALL', '' FROM identity_account WHERE role = 'STUDENT'
    UNION ALL
    SELECT m.username, 'ROOM_MANAGE', 'ROOM', m.room_id FROM seat_room_manager m
    JOIN identity_account a ON a.username = m.username WHERE a.role = 'ROOM_ADMIN';
