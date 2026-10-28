CREATE TABLE m2_room (
    id VARCHAR(64) PRIMARY KEY,
    name VARCHAR(128) NOT NULL,
    building_code VARCHAR(64) NOT NULL,
    building_name VARCHAR(128) NOT NULL,
    room_number VARCHAR(64) NOT NULL,
    capacity INT NOT NULL CHECK (capacity BETWEEN 1 AND 10000),
    department_id VARCHAR(64) NOT NULL,
    access_scope VARCHAR(16) NOT NULL CHECK (access_scope IN ('CAMPUS', 'DEPARTMENT')),
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    UNIQUE (building_code, room_number)
);
CREATE INDEX idx_m2_room_scope ON m2_room(access_scope, department_id, enabled);

CREATE TABLE m2_room_opening_window (
    room_id VARCHAR(64) NOT NULL,
    day_of_week INT NOT NULL CHECK (day_of_week BETWEEN 1 AND 7),
    start_minute INT NOT NULL CHECK (start_minute BETWEEN 0 AND 1439),
    end_minute INT NOT NULL CHECK (end_minute BETWEEN 1 AND 1440),
    PRIMARY KEY (room_id, day_of_week, start_minute),
    FOREIGN KEY (room_id) REFERENCES m2_room(id),
    CHECK (start_minute < end_minute)
);
