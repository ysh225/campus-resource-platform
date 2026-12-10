CREATE TABLE seat_building (
    name varchar(80) PRIMARY KEY CHECK (name = btrim(name) AND name <> '')
);

ALTER TABLE seat_room
    ADD COLUMN building varchar(80) REFERENCES seat_building(name),
    ADD COLUMN floor integer CHECK (floor <> 0),
    ADD COLUMN room_number varchar(40) CHECK (room_number = btrim(room_number) AND room_number <> ''),
    ADD CONSTRAINT seat_room_address_complete CHECK (num_nonnulls(building, floor, room_number) IN (0, 3)),
    ADD CONSTRAINT seat_room_address_unique UNIQUE (building, floor, room_number);
