INSERT INTO seat_room(id, name, department, open_hour, close_hour) VALUES
    ('library', '图书馆 · 静思阅览室', NULL, 8, 22),
    ('cs-lab', '信息楼 · 研习室', 'CS', 8, 22)
ON CONFLICT (id) DO NOTHING;

INSERT INTO seat_catalog(id, room_id, label, outlet)
SELECT 'lib-' || n, 'library', 'A' || lpad(n::text, 2, '0'),
       CASE n % 3 WHEN 1 THEN 'FIXED' WHEN 2 THEN 'RAIL' ELSE 'NONE' END
FROM generate_series(1,12) AS n
ON CONFLICT (id) DO NOTHING;

INSERT INTO seat_catalog(id, room_id, label, outlet)
SELECT 'cs-' || n, 'cs-lab', 'B' || lpad(n::text, 2, '0'),
       CASE n % 3 WHEN 1 THEN 'FIXED' WHEN 2 THEN 'RAIL' ELSE 'NONE' END
FROM generate_series(1,6) AS n
ON CONFLICT (id) DO NOTHING;

INSERT INTO seat_room_manager(room_id, username) VALUES
    ('library', 'admin'), ('cs-lab', 'admin')
ON CONFLICT DO NOTHING;
