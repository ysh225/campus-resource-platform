package edu.campus.seat;

import edu.campus.audit.AuditLog;
import edu.campus.identity.AccessRules;

import org.springframework.dao.DuplicateKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.LocalDate;
import java.util.List;
import java.util.Set;
import java.util.stream.IntStream;

@Service
class SeatMaintenance {
    record Room(
            String id,
            String name,
            String department,
            int openHour,
            int closeHour,
            List<Integer> weekdays,
            boolean enabled,
            boolean retired,
            String building,
            Integer floor,
            String roomNumber) {}

    record Seat(String id, String label, String outlet, boolean enabled, boolean retired) {}

    record Stats(
            String roomId,
            String roomName,
            int reservations,
            int checkedIn,
            int violations,
            int cancelled,
            String building,
            Integer floor,
            String roomNumber) {}

    record Settings(Integer maxHours) {}

    private record ScopedStats(Stats counts, String department) {}

    private final JdbcTemplate db;
    private final Clock clock;
    private final AccessRules access;
    private final AuditLog audit;
    private final SeatService seats;

    SeatMaintenance(
            JdbcTemplate db, Clock clock, AccessRules access, AuditLog audit, SeatService seats) {
        this.db = db;
        this.clock = clock;
        this.access = access;
        this.audit = audit;
        this.seats = seats;
    }

    static List<Integer> days(int mask) {
        return IntStream.rangeClosed(1, 7)
                .filter(d -> (mask & (1 << (d - 1))) != 0)
                .boxed()
                .toList();
    }

    private Room room(ResultSet rs, int i) throws SQLException {
        return new Room(
                rs.getString("id"),
                rs.getString("name"),
                rs.getString("department"),
                rs.getInt("open_hour"),
                rs.getInt("close_hour"),
                days(rs.getInt("weekdays")),
                rs.getBoolean("enabled"),
                rs.getBoolean("retired"),
                rs.getString("building"),
                rs.getObject("floor", Integer.class),
                rs.getString("room_number"));
    }

    private Room findRoom(String id, boolean lock) {
        return db
                .query(
                        "SELECT * FROM seat_room WHERE id=?" + (lock ? " FOR UPDATE" : ""),
                        this::room,
                        id)
                .stream()
                .findFirst()
                .orElseThrow(() -> error(HttpStatus.NOT_FOUND, "教室不存在"));
    }

    List<Room> rooms(String user) {
        var rights = access.snapshot(user);
        if (!rights.has("ROOM_MANAGE")) throw error(HttpStatus.FORBIDDEN, "没有教室管理权限");
        return db.query("SELECT * FROM seat_room ORDER BY retired,building,floor,room_number,name,id", this::room).stream()
                .filter(r -> rights.allows("ROOM_MANAGE", r.id, r.department))
                .toList();
    }

    private Room authorizedRoom(String user, String id, boolean lock) {
        Room r = findRoom(id, lock);
        access.require(user, "ROOM_MANAGE", id, r.department);
        return r;
    }

    @Transactional
    public Room saveRoom(String user, String id, Room input, boolean create) {
        if (input == null
                || !validId(id)
                || input.name == null
                || input.name.isBlank()
                || input.name.length() > 100
                || input.openHour < 0
                || input.closeHour > 24
                || input.openHour >= input.closeHour
                || input.weekdays == null
                || input.weekdays.isEmpty()
                || input.weekdays.stream().anyMatch(d -> d == null || d < 1 || d > 7))
            throw error(HttpStatus.BAD_REQUEST, "请检查教室名称、开放时间和开放日");
        String dept =
                input.department == null || input.department.isBlank()
                        ? null
                        : input.department.strip();
        int mask = input.weekdays.stream().distinct().mapToInt(day -> 1 << (day - 1)).sum();
        if (create) {
            access.require(user, "ROOM_MANAGE", null, dept);
        } else {
            Room old = authorizedRoom(user, id, true);
            if (old.retired) throw error(HttpStatus.CONFLICT, "教室已注销");
            access.require(user, "ROOM_MANAGE", id, dept);
            if (conflictsWithSchedule(
                    id, input.enabled, dept, input.openHour, input.closeHour, mask))
                throw error(HttpStatus.CONFLICT, "开放设置与现有预约冲突，请在预约结束后调整");
        }

        String building = input.building == null ? null : input.building.strip();
        String number = input.roomNumber == null ? null
                : input.roomNumber.strip().toUpperCase(java.util.Locale.ROOT);
        if (create || building != null || input.floor != null || number != null) {
            if (building == null || building.isBlank() || building.length() > 80
                    || input.floor == null || input.floor == 0
                    || number == null || number.isBlank() || number.length() > 40)
                throw error(HttpStatus.BAD_REQUEST, "请填写完整的教学楼、楼层（非零整数）和房号");
            db.update("INSERT INTO seat_building(name) VALUES (?) ON CONFLICT DO NOTHING", building);
        }

        try {
            if (create) {
                int changed = db.update("""
                        INSERT INTO seat_room(id,name,department,open_hour,close_hour,weekdays,enabled,
                                              building,floor,room_number)
                        VALUES (?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING
                        """, id, input.name.strip(), dept, input.openHour, input.closeHour, mask,
                        input.enabled, building, input.floor, number);
                if (changed == 0) throw error(HttpStatus.CONFLICT, "教室编号已存在");
            } else {
                // Older clients omit the address when editing hours or availability.
                db.update("""
                        UPDATE seat_room SET name=?,department=?,open_hour=?,close_hour=?,weekdays=?,enabled=?,
                            building=coalesce(?,building),floor=coalesce(?,floor),room_number=coalesce(?,room_number)
                        WHERE id=?
                        """, input.name.strip(), dept, input.openHour, input.closeHour, mask, input.enabled,
                        building, input.floor, number, id);
            }
        } catch (DuplicateKeyException duplicate) {
            throw error(HttpStatus.CONFLICT, "该教学楼同一楼层已有此房号");
        }
        audit.record(user, create ? "CREATE_ROOM" : "UPDATE_ROOM", "ROOM", id, input.name.strip());
        return findRoom(id, false);
    }

    @Transactional
    public void retireRoom(String user, String id) {
        authorizedRoom(user, id, true);
        if (conflictsWithSchedule(id, false, null, 0, 24, 127))
            throw error(HttpStatus.CONFLICT, "教室仍有有效预约");
        if (db.update(
                        "UPDATE seat_room SET retired=true,enabled=false WHERE id=? AND NOT"
                            + " retired",
                        id)
                > 0) audit.record(user, "RETIRE_ROOM", "ROOM", id, "注销教室");
    }

    List<Seat> catalog(String user, String id) {
        authorizedRoom(user, id, false);
        return seatsInRoom(id);
    }

    List<Seat> seatsForHistory(String user, String id) {
        Room room = findRoom(id, false);
        access.require(user, "OPERATIONS_READ", id, room.department);
        return seatsInRoom(id);
    }

    private List<Seat> seatsInRoom(String id) {
        return db.query(
                "SELECT * FROM seat_catalog WHERE room_id=? ORDER BY retired,label,id",
                (rs, n) ->
                        new Seat(
                                rs.getString("id"),
                                rs.getString("label"),
                                rs.getString("outlet"),
                                rs.getBoolean("enabled"),
                                rs.getBoolean("retired")),
                id);
    }

    @Transactional
    public Seat saveSeat(String user, String roomId, String id, Seat input, boolean create) {
        Room room = authorizedRoom(user, roomId, true);
        if (room.retired) throw error(HttpStatus.CONFLICT, "教室已注销");
        if (input == null
                || !validId(id)
                || input.label == null
                || input.label.isBlank()
                || input.label.length() > 40
                || input.outlet == null
                || !Set.of("FIXED", "RAIL", "NONE").contains(input.outlet))
            throw error(HttpStatus.BAD_REQUEST, "请检查座位名称和插座类型");
        if (create) {
            int n =
                    db.update(
                            """
INSERT INTO seat_catalog(id,room_id,label,outlet,enabled) VALUES (?,?,?,?,?)
ON CONFLICT DO NOTHING
""",
                            id,
                            roomId,
                            input.label.strip(),
                            input.outlet,
                            input.enabled);
            if (n == 0) throw error(HttpStatus.CONFLICT, "座位编号或名称已存在");
        } else {
            if (!input.enabled) ensureSeatCanClose(roomId, id);
            if (Boolean.TRUE.equals(
                    db.queryForObject(
                            """
SELECT EXISTS(SELECT 1 FROM seat_catalog WHERE room_id=? AND label=? AND id<>?)
""",
                            Boolean.class,
                            roomId,
                            input.label.strip(),
                            id))) throw error(HttpStatus.CONFLICT, "座位名称已存在");
            int n =
                    db.update(
                            "UPDATE seat_catalog SET label=?,outlet=?,enabled=? WHERE room_id=? AND"
                                + " id=? AND NOT retired",
                            input.label.strip(),
                            input.outlet,
                            input.enabled,
                            roomId,
                            id);
            if (n == 0) throw error(HttpStatus.NOT_FOUND, "座位不存在或已注销");
        }
        audit.record(user, create ? "CREATE_SEAT" : "UPDATE_SEAT", "SEAT", id, roomId);
        return new Seat(id, input.label.strip(), input.outlet, input.enabled, false);
    }

    @Transactional
    public void retireSeat(String user, String roomId, String id) {
        authorizedRoom(user, roomId, true);
        ensureSeatCanClose(roomId, id);
        int n =
                db.update(
                        "UPDATE seat_catalog SET retired=true,enabled=false WHERE id=? AND"
                            + " room_id=? AND NOT retired",
                        id,
                        roomId);
        if (n == 0) throw error(HttpStatus.NOT_FOUND, "座位不存在或已注销");
        audit.record(user, "RETIRE_SEAT", "SEAT", id, roomId);
    }

    private void ensureSeatCanClose(String room, String seat) {
        Boolean occupied =
                db.queryForObject(
                        """
SELECT EXISTS(SELECT 1 FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
WHERE s.room_id=? AND b.seat_id=? AND b.missed_at IS NULL AND b.repair_ticket IS NULL AND b.ends_at>?)
""",
                        Boolean.class,
                        room,
                        seat,
                        Timestamp.from(clock.instant()));
        if (Boolean.TRUE.equals(occupied)) throw error(HttpStatus.CONFLICT, "座位仍有有效预约");
    }

    private boolean conflictsWithSchedule(
            String room, boolean enabled, String department, int open, int close, int mask) {
        return Boolean.TRUE.equals(
                db.queryForObject(
                        """
WITH commitments AS (
    SELECT b.starts_at,b.ends_at,a.department AS required_department,false AS whole_room
    FROM seat_reservation b JOIN seat_catalog s ON b.seat_id=s.id
    JOIN identity_account a ON a.username=b.username WHERE s.room_id=? AND b.missed_at IS NULL AND b.repair_ticket IS NULL
    UNION ALL
    SELECT h.starts_at,h.ends_at,r.department,true FROM seat_room_hold h
    JOIN seat_room r ON r.id=h.room_id WHERE h.room_id=? AND h.released_at IS NULL
)
SELECT EXISTS(SELECT 1 FROM commitments b WHERE b.ends_at>?
  AND (NOT ? OR ((b.whole_room OR cast(? AS text) IS NOT NULL) AND b.required_department IS DISTINCT FROM ?)
    OR (? & (1 << (extract(isodow FROM b.starts_at AT TIME ZONE 'Asia/Shanghai')::int-1)))=0
    OR extract(hour FROM b.starts_at AT TIME ZONE 'Asia/Shanghai')<?
    OR (b.ends_at AT TIME ZONE 'Asia/Shanghai') >
         date_trunc('day', b.starts_at AT TIME ZONE 'Asia/Shanghai') + (? * interval '1 hour')))
""",
                        Boolean.class,
                        room,
                        room,
                        Timestamp.from(clock.instant()),
                        enabled,
                        department,
                        department,
                        mask,
                        open,
                        close));
    }

    Settings settings(String user) {
        access.require(user, "SETTINGS_MANAGE", null, null);
        return new Settings(seats.maxHours());
    }

    @Transactional
    public Settings changeLimit(String user, Settings input) {
        access.require(user, "SETTINGS_MANAGE", null, null);
        if (input == null || input.maxHours == null || input.maxHours < 1 || input.maxHours > 24)
            throw error(HttpStatus.BAD_REQUEST, "单次预约上限应在 1 至 24 小时之间");
        db.update("UPDATE seat_settings SET max_hours=? WHERE singleton", input.maxHours);
        audit.record(user, "UPDATE_LIMIT", "SETTINGS", "seat.maxHours", input.maxHours.toString());
        return input;
    }

    List<Stats> stats(String user, LocalDate date, String roomId) {
        var rights = access.snapshot(user);
        if (!rights.has("OPERATIONS_READ")) throw error(HttpStatus.FORBIDDEN, "没有运营统计权限");
        if (roomId != null) {
            Room room = findRoom(roomId, false);
            access.require(user, "OPERATIONS_READ", roomId, room.department);
        }
        return db
                .query(
                        """
SELECT r.id,r.name,r.department,r.building,r.floor,r.room_number,count(b.id) AS reserved,count(b.checked_in_at) AS checked,
       count(b.missed_at) AS missed, count(b.missed_at)+count(b.repair_ticket) AS cancelled
FROM seat_room r LEFT JOIN seat_catalog s ON s.room_id=r.id LEFT JOIN seat_reservation b ON b.seat_id=s.id
    AND b.starts_at>=? AND b.starts_at<?
WHERE (cast(? AS text) IS NULL OR r.id=?) GROUP BY r.id,r.name,r.department ORDER BY r.name,r.id
""",
                        (rs, n) ->
                                new ScopedStats(
                                        new Stats(
                                                rs.getString("id"),
                                                rs.getString("name"),
                                                rs.getInt("reserved"),
                                                rs.getInt("checked"),
                                                rs.getInt("missed"),
                                                rs.getInt("cancelled"),
                                                rs.getString("building"),
                                                rs.getObject("floor", Integer.class),
                                                rs.getString("room_number")),
                                        rs.getString("department")),
                        Timestamp.from(date.atStartOfDay(SeatTime.CAMPUS_ZONE).toInstant()),
                        Timestamp.from(
                                date.plusDays(1).atStartOfDay(SeatTime.CAMPUS_ZONE).toInstant()),
                        roomId,
                        roomId)
                .stream()
                .filter(row -> rights.allows("OPERATIONS_READ", row.counts.roomId, row.department))
                .map(ScopedStats::counts)
                .toList();
    }

    private static boolean validId(String value) {
        return value != null && value.matches("[A-Za-z0-9_-]{1,64}");
    }

    private static ResponseStatusException error(HttpStatus status, String message) {
        return new ResponseStatusException(status, message);
    }
}
