-- Keep the address shown on an application stable when the room directory is edited.
ALTER TABLE room_application
    ADD COLUMN building text,
    ADD COLUMN floor integer,
    ADD COLUMN room_number text;

UPDATE room_application AS a
SET building = r.building, floor = r.floor, room_number = r.room_number
FROM seat_room AS r
WHERE r.id = a.room_id AND r.building IS NOT NULL;
