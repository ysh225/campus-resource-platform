CREATE TABLE identity_account (
    username     varchar(80) PRIMARY KEY,
    display_name varchar(120) NOT NULL,
    department   varchar(80) NOT NULL,
    role         varchar(40) NOT NULL CHECK (role IN ('STUDENT', 'ROOM_ADMIN')),
    password_hash varchar(100) NOT NULL
);
