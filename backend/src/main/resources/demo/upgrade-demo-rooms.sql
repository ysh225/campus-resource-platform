-- Local demo data only. Match original names and addresses so administrator edits survive restarts.
WITH original_rooms(id, old_name, old_building, floor, number, new_name, building) AS (
    VALUES ('library', '图书馆 · 静思阅览室', '图书馆', 2, '201', '静思阅览室', '图书馆'),
           ('cs-lab', '信息楼 · 研习室', '信息楼', 3, '301', '计算机研习室', '教学楼B'),
           ('cs-discussion', '讨论室', '信息楼', 3, '302', '小组讨论室', '教学楼B')
), originals AS (
    SELECT r.id, r.name AS old_name, r.building AS old_building, r.floor AS old_floor,
           r.room_number AS old_number, o.new_name, o.building, o.floor, o.number
    FROM seat_room r JOIN original_rooms o ON o.id = r.id AND o.old_name = r.name
    WHERE (r.building IS NULL OR (r.building, r.floor, r.room_number) = (o.old_building, o.floor, o.number))
      AND NOT EXISTS (
          SELECT 1 FROM seat_room other
          WHERE other.id <> r.id AND (other.building, other.floor, other.room_number) = (o.building, o.floor, o.number)
      )
), legacy_rooms AS (
    SELECT r.id, r.name AS old_name, f.new_name, f.building, f.floor,
           row_number() OVER (PARTITION BY f.building, f.floor ORDER BY r.id) AS position
    FROM seat_room r
    CROSS JOIN LATERAL (VALUES
        ('^rep-[0-9a-f]{10}$', r.id, '综合实验室', '教学楼B', 4),
        ('^mail-[0-9a-f]{8}$', r.id, '学习交流室', '图书馆', 2),
        ('^expire-[0-9a-f]{8}$', r.id, '学生活动室', '教学楼B', 2),
        ('^m2-[0-9a-f]{8}$', '整室验收', '教学研讨室', '教学楼A', 1),
        ('^ui-m2-[0-9a-f]{6}$', '教学研讨室 ' || right(r.id, 6), '协作研讨室', '教学楼B', 3),
        ('^ui-[0-9a-f]{6}$', '联合研讨室 ' || right(r.id, 6), '联合研讨室', '教学楼B', 4),
        ('^qa-[0-9a-f]{8}$', '验收教室 ' || right(r.id, 8), '专题阅览室', '图书馆', 3)
    ) AS f(id_pattern, old_name, new_name, building, floor)
    WHERE r.building IS NULL AND r.id ~ f.id_pattern AND r.name = f.old_name
), occupied AS (
    SELECT building, floor, room_number AS number FROM seat_room WHERE building IS NOT NULL
    UNION
    SELECT building, floor, number FROM originals
), demand AS (
    SELECT building, floor, count(*) AS needed FROM legacy_rooms GROUP BY building, floor
), free_numbers AS (
    SELECT d.building, d.floor, addr.number,
           row_number() OVER (PARTITION BY d.building, d.floor ORDER BY slot) AS position
    FROM demand d
    CROSS JOIN LATERAL generate_series(1, d.needed + (
        SELECT count(*) FROM occupied o WHERE o.building = d.building AND o.floor = d.floor
    )) AS slots(slot)
    CROSS JOIN LATERAL (SELECT d.floor::text || lpad(slot::text, greatest(2, length(slot::text)), '0') AS number) addr
    WHERE NOT EXISTS (SELECT 1 FROM occupied o WHERE (o.building, o.floor, o.number) = (d.building, d.floor, addr.number))
), changes AS (
    SELECT * FROM originals
    UNION ALL
    SELECT l.id, l.old_name, NULL, NULL, NULL, l.new_name, l.building, l.floor, n.number
    FROM legacy_rooms l JOIN free_numbers n USING (building, floor, position)
), moved AS (
    UPDATE seat_room r SET name = c.new_name, building = c.building, floor = c.floor, room_number = c.number
    FROM changes c WHERE r.id = c.id
    RETURNING r.id, r.name, r.building, r.floor, r.room_number, c.old_name, c.old_building, c.old_floor, c.old_number
), original_seats AS (
    UPDATE seat_catalog s SET label = 'A01' FROM moved m
    WHERE s.room_id = m.id AND s.id = m.id || '-A' AND s.label = 'A' AND m.old_name = m.id
      AND NOT EXISTS (SELECT 1 FROM seat_catalog other WHERE other.room_id = m.id AND other.label = 'A01')
), applications AS (
    UPDATE room_application a SET room_name = m.name, building = m.building, floor = m.floor, room_number = m.room_number
    FROM moved m WHERE a.room_id = m.id AND a.room_name = m.old_name
      AND (a.building IS NULL OR (a.building, a.floor, a.room_number) = (m.old_building, m.old_floor, m.old_number))
)
UPDATE repair_order t SET room_name = m.name
FROM moved m WHERE t.room_id = m.id AND t.room_name = m.old_name;

-- An independently configured classroom can still refer to the old building.
DELETE FROM seat_building b
WHERE b.name = '信息楼' AND NOT EXISTS (SELECT 1 FROM seat_room r WHERE r.building = b.name);

-- Match old generated fixtures against their own room and original field value.
UPDATE room_application a
SET purpose = fixture.purpose
FROM (VALUES ('应用系统设计讨论'), ('讨论时段调整')) AS fixture(purpose)
WHERE a.room_id ~ '^ui-m2-[0-9a-f]{6}$'
  AND a.applicant = 'applicant'
  AND a.purpose = fixture.purpose || ' ' || right(a.room_id, 6);

UPDATE access_role role
SET display_name = r.name || '管理员（' || r.building || ' ' || r.floor || '楼 ' || r.room_number || '）'
FROM seat_room r
WHERE role.display_name IS NULL AND NOT role.builtin AND r.room_number IS NOT NULL
  AND ((r.id ~ '^qa-[0-9a-f]{8}$' AND role.name = '验收教室管理-' || right(r.id, 8))
    OR (r.id ~ '^ui-[0-9a-f]{6}$' AND role.name = '研讨室查验 ' || right(r.id, 6)));
