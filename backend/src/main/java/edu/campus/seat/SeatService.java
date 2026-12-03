package edu.campus.seat;

import edu.campus.identity.IdentityAccounts;
import java.security.SecureRandom;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZonedDateTime;
import java.util.List;
import java.util.Set;
import java.util.UUID;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.core.env.Environment;
import org.springframework.core.env.Profiles;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import static edu.campus.seat.SeatTime.CAMPUS_ZONE;

@Service
public class SeatService {
    record Room(String id, String name, String department) {}
    record Seat(String id, String roomId, String roomName, String label, String outlet) {}
    record Reservation(UUID id, String seatId, String roomId, String roomName, String seatLabel,
                       LocalDate date, int startHour, int endHour, String status) {}
    record DoorCode(String roomId, String roomName, LocalDate date, String code) {}
    record CampusTime(LocalDate date, int hour, int minute, int maxHours, boolean fixed,
                      Instant now, boolean canBookCurrentHour) {}
    private record Slot(Instant start, Instant end) {}
    private record RoomLimits(int open, int close, String department, boolean enabled) {}
    private record Claim(Instant start, Instant checkedInAt) {}

    private static final Set<String> OUTLETS = Set.of("FIXED", "RAIL", "NONE");
    private static final String RESERVATIONS = """
        SELECT b.id, b.seat_id, r.id AS room_id, r.name AS room_name, s.label,
               b.starts_at, b.ends_at, b.checked_in_at
        FROM seat_reservation b JOIN seat_catalog s ON s.id = b.seat_id
        JOIN seat_room r ON r.id = s.room_id
        """;
    private final JdbcTemplate jdbc;
    private final IdentityAccounts accounts;
    private final Clock clock;
    private final int maxHours;
    private final boolean fixed;
    private final SecureRandom random = new SecureRandom();

    SeatService(JdbcTemplate jdbc, IdentityAccounts accounts, Clock clock,
                @Value("${CAMPUS_SEAT_MAX_HOURS:4}") int maxHours,
                Environment environment) {
        if (maxHours < 1 || maxHours > 24) {
            throw new IllegalArgumentException("CAMPUS_SEAT_MAX_HOURS must be between 1 and 24");
        }
        this.jdbc = jdbc;
        this.accounts = accounts;
        this.clock = clock;
        this.maxHours = maxHours;
        this.fixed = environment.acceptsProfiles(Profiles.of("local"))
            && !environment.getProperty("CAMPUS_DEMO_INSTANT", "").isBlank();
    }

    CampusTime time() {
        var now = clock.instant().atZone(CAMPUS_ZONE);
        return new CampusTime(now.toLocalDate(), now.getHour(), now.getMinute(), maxHours, fixed,
            now.toInstant(), now.getMinute() == 0 && now.getSecond() == 0 && now.getNano() == 0);
    }

    List<Room> rooms(String user) {
        var account = accounts.requireAccount(user);
        String condition;
        Object parameter;
        if ("STUDENT".equals(account.role())) {
            condition = "(r.department IS NULL OR r.department = ?)";
            parameter = account.department();
        } else if ("ROOM_ADMIN".equals(account.role())) {
            condition = "EXISTS (SELECT 1 FROM seat_room_manager m WHERE m.room_id=r.id AND m.username=?)";
            parameter = user;
        } else {
            throw forbidden();
        }
        return jdbc.query("SELECT r.id, r.name, r.department FROM seat_room r WHERE r.enabled AND "
                + condition + " ORDER BY r.name, r.id",
            (rs, row) -> new Room(rs.getString("id"), rs.getString("name"), rs.getString("department")), parameter);
    }

    private String studentDepartment(String user) {
        var account = accounts.requireAccount(user);
        if (!"STUDENT".equals(account.role())) throw forbidden();
        return account.department();
    }

    private Slot slot(LocalDate date, Integer start, Integer end) {
        if (date == null || start == null || end == null || start < 0 || end > 24 || end <= start) {
            throw bad("请选择有效的日期和整点起止时间");
        }
        if (end - start > maxHours) throw bad("单次最多预约 " + maxHours + " 小时");
        var day = date.atStartOfDay(CAMPUS_ZONE);
        var startAt = day.plusHours(start).toInstant();
        if (startAt.isBefore(clock.instant())) throw bad("开始时间已过，请选择后续时段");
        return new Slot(startAt, day.plusHours(end).toInstant());
    }

    List<Seat> search(String user, LocalDate date, Integer start, Integer end, String roomId, String outlet) {
        String dept = studentDepartment(user);
        Slot slot = slot(date, start, end);
        if (outlet != null && !OUTLETS.contains(outlet)) throw bad("插座类型无效");
        return jdbc.query("""
            SELECT s.id, s.label, s.outlet, r.id AS room_id, r.name
            FROM seat_catalog s JOIN seat_room r ON r.id=s.room_id
            WHERE r.enabled AND s.enabled AND (r.department IS NULL OR r.department=?)
              AND r.open_hour<=? AND r.close_hour>=?
              AND (CAST(? AS text) IS NULL OR r.id=?) AND (CAST(? AS text) IS NULL OR s.outlet=?)
              AND NOT EXISTS (SELECT 1 FROM seat_reservation b
                              WHERE b.seat_id=s.id AND b.starts_at<? AND b.ends_at>?)
            ORDER BY r.name, s.label, s.id
            """, (rs,row) -> new Seat(rs.getString("id"), rs.getString("room_id"), rs.getString("name"),
                                      rs.getString("label"), rs.getString("outlet")),
            dept, start, end, roomId, roomId, outlet, outlet, Timestamp.from(slot.end), Timestamp.from(slot.start));
    }

    @Transactional
    public Reservation book(String user, String seatId, LocalDate date, Integer start, Integer end) {
        String dept = studentDepartment(user);
        if (seatId == null || seatId.isBlank()) throw bad("请选择座位");
        var rows = jdbc.query("""
            SELECT r.open_hour, r.close_hour, r.department, (r.enabled AND s.enabled) AS enabled
            FROM seat_room r JOIN seat_catalog s ON s.room_id=r.id WHERE s.id=? FOR UPDATE OF r
            """, (rs,n) -> new RoomLimits(rs.getInt("open_hour"),rs.getInt("close_hour"),
                                          rs.getString("department"),rs.getBoolean("enabled")), seatId);
        if (rows.isEmpty()) throw missing();
        var room = rows.getFirst();
        if (room.department != null && !room.department.equals(dept)) throw forbidden();
        Slot window = slot(date, start, end);
        if (!room.enabled || start < room.open || end > room.close) throw conflict("座位已停用或所选时段未开放");
        Boolean occupied = jdbc.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_reservation WHERE seat_id=? AND starts_at<? AND ends_at>?)
            """, Boolean.class, seatId, Timestamp.from(window.end), Timestamp.from(window.start));
        if (Boolean.TRUE.equals(occupied)) throw conflict("该座位在所选时段已有预约");
        UUID id = UUID.randomUUID();
        jdbc.update("""
            INSERT INTO seat_reservation(id, seat_id, username, starts_at, ends_at, created_at)
            VALUES (?,?,?,?,?,?)
            """, id, seatId, user, Timestamp.from(window.start), Timestamp.from(window.end), Timestamp.from(clock.instant()));
        return reservation(id);
    }

    List<Reservation> history(String user) {
        studentDepartment(user);
        return jdbc.query(RESERVATIONS+" WHERE b.username=? ORDER BY b.created_at DESC, b.id DESC",
            this::mapReservation, user);
    }

    private Reservation reservation(UUID id) {
        return jdbc.queryForObject(RESERVATIONS+" WHERE b.id=?", this::mapReservation, id);
    }

    private Reservation mapReservation(ResultSet rs, int row) throws SQLException {
        ZonedDateTime start = rs.getTimestamp("starts_at").toInstant().atZone(CAMPUS_ZONE);
        ZonedDateTime end = rs.getTimestamp("ends_at").toInstant().atZone(CAMPUS_ZONE);
        return new Reservation(rs.getObject("id",UUID.class), rs.getString("seat_id"), rs.getString("room_id"),
            rs.getString("room_name"), rs.getString("label"), start.toLocalDate(), start.getHour(),
            end.toLocalDate().equals(start.toLocalDate()) ? end.getHour() : 24,
            rs.getTimestamp("checked_in_at") == null ? "RESERVED" : "CHECKED_IN");
    }

    @Transactional
    public DoorCode displayCode(String user, String roomId) {
        if (!"ROOM_ADMIN".equals(accounts.requireAccount(user).role())) throw forbidden();
        List<String> names = jdbc.queryForList("""
            SELECT r.name FROM seat_room r JOIN seat_room_manager m ON m.room_id=r.id
            WHERE r.id=? AND r.enabled AND m.username=? FOR UPDATE OF r
            """, String.class, roomId, user);
        if (names.isEmpty()) throw forbidden();
        LocalDate day = clock.instant().atZone(CAMPUS_ZONE).toLocalDate();
        while (true) {
            var existing = jdbc.queryForList("SELECT code FROM seat_room_code WHERE room_id=? AND day=?",
                String.class, roomId, day);
            if (!existing.isEmpty()) return new DoorCode(roomId,names.getFirst(),day,existing.getFirst());
            String code = "%08X".formatted(random.nextInt());
            if (jdbc.update("INSERT INTO seat_room_code(room_id,day,code) VALUES (?,?,?) ON CONFLICT DO NOTHING",
                    roomId,day,code) == 1) return new DoorCode(roomId,names.getFirst(),day,code);
        }
    }

    @Transactional
    public Reservation checkIn(String user, UUID id, String code) {
        studentDepartment(user);
        List<String> rooms = jdbc.queryForList("""
            SELECT r.id FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
            JOIN seat_room r ON r.id=s.room_id WHERE b.id=? AND b.username=? FOR UPDATE OF r
            """,String.class,id,user);
        if (rooms.isEmpty()) throw missing();
        Claim claim = jdbc.queryForObject("""
            SELECT starts_at,checked_in_at FROM seat_reservation WHERE id=? AND username=? FOR UPDATE
            """, (rs,n) -> {
                Timestamp checked = rs.getTimestamp("checked_in_at");
                return new Claim(rs.getTimestamp("starts_at").toInstant(),
                    checked == null ? null : checked.toInstant());
            },id,user);
        if (claim.checkedInAt != null) return reservation(id);
        Instant now = clock.instant();
        if (now.isBefore(claim.start)) throw conflict("签到时间未到");
        if (!now.isBefore(claim.start.plus(Duration.ofMinutes(15)))) throw conflict("签到时间已截止");
        if (code == null || code.isBlank()) throw bad("请输入教室屏幕上的签到码");
        Boolean matches = jdbc.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_room_code WHERE room_id=? AND day=? AND code=?)
            """, Boolean.class,rooms.getFirst(), now.atZone(CAMPUS_ZONE).toLocalDate(), code.strip().toUpperCase(java.util.Locale.ROOT));
        if (!Boolean.TRUE.equals(matches)) throw bad("签到码有误，请核对当前教室屏幕");
        jdbc.update("UPDATE seat_reservation SET checked_in_at=? WHERE id=?",Timestamp.from(now),id);
        return reservation(id);
    }

    private static ResponseStatusException bad(String message) { return new ResponseStatusException(HttpStatus.BAD_REQUEST,message); }
    private static ResponseStatusException conflict(String message) { return new ResponseStatusException(HttpStatus.CONFLICT,message); }
    private static ResponseStatusException missing() { return new ResponseStatusException(HttpStatus.NOT_FOUND,"记录不存在或无权查看"); }
    private static ResponseStatusException forbidden() { return new ResponseStatusException(HttpStatus.FORBIDDEN,"当前账号无权操作该资源"); }
}
