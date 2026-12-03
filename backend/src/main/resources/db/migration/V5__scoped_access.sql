ALTER TABLE identity_account DROP CONSTRAINT identity_account_role_check;
ALTER TABLE identity_account ADD CHECK (role IN ('STUDENT','ROOM_ADMIN','STAFF'));

CREATE TABLE access_role (
    name varchar(80) PRIMARY KEY,
    builtin boolean NOT NULL DEFAULT false
);
CREATE TABLE access_role_permission (
    role_name varchar(80) NOT NULL REFERENCES access_role(name),
    permission varchar(40) NOT NULL,
    PRIMARY KEY (role_name, permission)
);
CREATE TABLE access_grant (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username varchar(80) NOT NULL REFERENCES identity_account(username),
    role_name varchar(80) NOT NULL REFERENCES access_role(name),
    scope varchar(16) NOT NULL CHECK (scope IN ('ALL','DEPARTMENT','ROOM')),
    scope_value text NOT NULL,
    CHECK ((scope='ALL') = (scope_value='')),
    UNIQUE (username, role_name, scope, scope_value)
);
INSERT INTO access_role(name,builtin) VALUES ('系统管理员',true),('运营查看',true),
    ('教室申请',true),('院系审批',true),('场地审批',true);
INSERT INTO access_role_permission VALUES
    ('系统管理员','AUTH_MANAGE'),('系统管理员','ROOM_MANAGE'),('系统管理员','SETTINGS_MANAGE'),('系统管理员','AUDIT_READ'),
    ('运营查看','OPERATIONS_READ'),('教室申请','ROOM_APPLY'),('院系审批','DEPT_APPROVE'),('场地审批','VENUE_APPROVE');
