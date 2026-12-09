INSERT INTO seat_building(name) VALUES ('图书馆'), ('信息楼'), ('教学楼A'), ('教学楼B')
ON CONFLICT DO NOTHING;

-- Backfill only the original demo records on an existing installation.
UPDATE seat_room r SET building=d.building, floor=d.floor, room_number=d.number
FROM (VALUES ('library','图书馆 · 静思阅览室','图书馆',2,'201'),
             ('cs-lab','信息楼 · 研习室','信息楼',3,'301')) AS d(id,name,building,floor,number)
WHERE r.id=d.id AND r.name=d.name AND r.building IS NULL
  AND NOT EXISTS (SELECT 1 FROM seat_room other WHERE other.building=d.building
                  AND other.floor=d.floor AND other.room_number=d.number);

INSERT INTO seat_room(id, name, department, open_hour, close_hour, building, floor, room_number) VALUES
    ('library', '图书馆 · 静思阅览室', NULL, 8, 22, '图书馆', 2, '201'),
    ('lib-reading', '文献阅览室', NULL, 8, 22, '图书馆', 3, '302'),
    ('cs-lab', '信息楼 · 研习室', 'CS', 8, 22, '信息楼', 3, '301'),
    ('cs-discussion', '讨论室', 'CS', 8, 22, '信息楼', 3, '302'),
    ('a-study-1', '自习一室', NULL, 8, 22, '教学楼A', 2, 'B102'),
    ('a-study-2', '自习二室', NULL, 8, 22, '教学楼A', 2, 'B103'),
    ('a-study-3', '自习三室', NULL, 8, 22, '教学楼A', 3, 'B301'),
    ('a-study-4', '自习四室', NULL, 8, 22, '教学楼A', 3, 'B302'),
    ('b-seminar', '研讨教室', NULL, 8, 22, '教学楼B', 1, '101'),
    ('b-study', '公共自习室', NULL, 8, 22, '教学楼B', 2, '202')
ON CONFLICT DO NOTHING;

-- Existing seat IDs and labels must continue to identify past bookings.
WITH inventory(room_id, prefix, label_prefix, seat_count) AS (VALUES
    ('library','lib-','A',12), ('cs-lab','cs-','B',6),
    ('lib-reading','lib-reading-','A',6), ('cs-discussion','cs-discussion-','A',6),
    ('a-study-1','a-study-1-','A',6), ('a-study-2','a-study-2-','A',6),
    ('a-study-3','a-study-3-','A',6), ('a-study-4','a-study-4-','A',6),
    ('b-seminar','b-seminar-','A',6), ('b-study','b-study-','A',6))
INSERT INTO seat_catalog(id, room_id, label, outlet)
SELECT i.prefix || n, i.room_id, i.label_prefix || lpad(n::text,2,'0'),
       CASE n % 3 WHEN 1 THEN 'FIXED' WHEN 2 THEN 'RAIL' ELSE 'NONE' END
FROM inventory i JOIN seat_room r ON r.id=i.room_id
CROSS JOIN LATERAL generate_series(1,i.seat_count) AS n
ON CONFLICT DO NOTHING;

INSERT INTO seat_room_manager(room_id, username)
SELECT id,'admin' FROM seat_room
WHERE id IN ('library','lib-reading','cs-lab','cs-discussion','a-study-1','a-study-2',
             'a-study-3','a-study-4','b-seminar','b-study')
ON CONFLICT DO NOTHING;
