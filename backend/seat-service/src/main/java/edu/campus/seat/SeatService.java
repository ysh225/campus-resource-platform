package edu.campus.seat;

import edu.campus.identity.IdentityAccounts;
import edu.campus.identity.AccessRules;
import edu.campus.audit.AuditLog;
import java.security.SecureRandom;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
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
    record Room(String id, String name, String department, String building, Integer floor, String roomNumber) {}
    record Seat(String id, String roomId, String roomName, String label, String outlet,
                String building, Integer floor, String roomNumber) {}
    record Reservation(UUID id, String reference, String seatId, String roomId, String roomName, String seatLabel,
                       LocalDate date, int startHour, int endHour, String status, UUID repairTicket, String repairReference, String cancelReason,
                       String building, Integer floor, String roomNumber, Instant checkInDeadline) {}
    record DoorCode(String roomId, String roomName, LocalDate date, String code,
                    String building, Integer floor, String roomNumber) {}
    record CampusTime(LocalDate date, int hour, int minute, int maxHours, boolean fixed,
                      Instant now, boolean canBookCurrentHour) {}
    private record Candidate(Seat seat, String department) {}
    private record Slot(Instant start, Instant end) {}
    private record RoomLimits(String id, int open, int close, int weekdays, String department, boolean enabled) {}
    private record Claim(SeatTime.CheckInWindow window, Instant checkedInAt, boolean missed, boolean repairCancelled) {}

    private static final Set<String> OUTLETS = Set.of("FIXED", "RAIL", "NONE");
    private static final String RESERVATIONS = """
        SELECT b.id, b.reference, ticket.reference AS repair_reference, b.seat_id, r.id AS room_id, r.name AS room_name, r.building, r.floor, r.room_number, s.label,
               b.starts_at, b.ends_at, b.created_at, b.checked_in_at, b.missed_at, b.repair_ticket
        FROM seat_reservation b JOIN seat_catalog s ON s.id = b.seat_id
        JOIN seat_room r ON r.id = s.room_id
        LEFT JOIN seat_repair_block ticket ON ticket.ticket_id = b.repair_ticket
        """;
    private final JdbcTemplate jdbc;
    private final IdentityAccounts accounts;
    private final Clock clock;
    private final int defaultMaxHours;
    private final AccessRules access;
    private final AuditLog audit;
    private final RoomOccupancy roomOccupancy;
    private final boolean fixed;
    private final SecureRandom random = new SecureRandom();

    SeatService(JdbcTemplate jdbc, IdentityAccounts accounts, Clock clock,
                @Value("${CAMPUS_SEAT_MAX_HOURS:4}") int maxHours,
                Environment environment, AccessRules access, AuditLog audit, RoomOccupancy roomOccupancy) {
        if (maxHours < 1 || maxHours > 24) {
            throw new IllegalArgumentException("CAMPUS_SEAT_MAX_HOURS must be between 1 and 24");
        }
        this.jdbc = jdbc;
        this.accounts = accounts;
        this.clock = clock;
        this.defaultMaxHours = maxHours;
        this.access = access;
        this.audit = audit;
        this.roomOccupancy = roomOccupancy;
        this.fixed = environment.acceptsProfiles(Profiles.of("local"))
            && !environment.getProperty("CAMPUS_DEMO_INSTANT", "").isBlank();
    }

    int maxHours() {
        Integer value = jdbc.queryForObject("SELECT max_hours FROM seat_settings WHERE singleton", Integer.class);
        return value == null ? defaultMaxHours : value;
    }

    CampusTime time() {
        var now = clock.instant().atZone(CAMPUS_ZONE);
        return new CampusTime(now.toLocalDate(), now.getHour(), now.getMinute(), maxHours(), fixed,
            now.toInstant(), true);
    }

    List<Room> rooms(String user) {
        var account = accounts.requireAccount(user);
        var rights = access.snapshot(user);
        return jdbc.query("SELECT * FROM seat_room WHERE enabled AND NOT retired ORDER BY building,floor,room_number,name,id",
            this::mapRoom).stream()
            .filter(r -> ((r.department == null || r.department.equals(account.department()))
                    && rights.allows("SEAT_BOOK",r.id,r.department)) || rights.allows("ROOM_MANAGE",r.id,r.department)).toList();
    }

    private Room mapRoom(ResultSet row, int index) throws SQLException {
        return new Room(row.getString("id"), row.getString("name"), row.getString("department"),
                row.getString("building"), row.getObject("floor", Integer.class), row.getString("room_number"));
    }

    private String studentDepartment(String user) {
        if (!access.has(user,"SEAT_BOOK")) throw forbidden();
        return accounts.requireAccount(user).department();
    }

    private Slot slot(LocalDate date, Integer start, Integer end, Instant now) {
        if (date == null || start == null || end == null || start < 0 || end > 24 || end <= start) {
            throw bad("请选择有效的日期和整点起止时间");
        }
        int maxHours = maxHours();
        if (end - start > maxHours) throw bad("单次最多预约 " + maxHours + " 小时");
        var day = date.atStartOfDay(CAMPUS_ZONE);
        var startAt = day.plusHours(start).toInstant();
        if (!day.plusHours(start + 1).toInstant().isAfter(now)) throw bad("请选择当前整点或之后的时段");
        return new Slot(startAt, day.plusHours(end).toInstant());
    }

    List<Seat> search(String user, LocalDate date, Integer start, Integer end, String roomId, String outlet) {
        return search(user, date, start, end, roomId, outlet, null);
    }

    List<Seat> search(String user, LocalDate date, Integer start, Integer end, String roomId, String outlet, String building) {
        String dept = studentDepartment(user);
        Slot slot = slot(date, start, end, clock.instant());
        if (outlet != null && !OUTLETS.contains(outlet)) throw bad("插座类型无效");
        var rights = access.snapshot(user);
        return jdbc.query("""
            SELECT s.id, s.label, s.outlet, r.id AS room_id, r.name, r.department, r.building, r.floor, r.room_number
            FROM seat_catalog s JOIN seat_room r ON r.id=s.room_id
            WHERE r.enabled AND s.enabled AND NOT r.retired AND NOT s.retired AND (r.weekdays & ?) <> 0 AND (r.department IS NULL OR r.department=?)
              AND r.open_hour<=? AND r.close_hour>=?
              AND (CAST(? AS text) IS NULL OR r.id=?) AND (CAST(? AS text) IS NULL OR s.outlet=?)
              AND (CAST(? AS text) IS NULL OR r.building=?)
              AND NOT EXISTS (SELECT 1 FROM seat_reservation b
                              WHERE b.seat_id=s.id AND b.missed_at IS NULL AND b.repair_ticket IS NULL
                                AND b.starts_at<? AND b.ends_at>?)
              AND NOT EXISTS (SELECT 1 FROM seat_repair_block x WHERE x.room_id=r.id AND x.released_at IS NULL)
              AND NOT EXISTS (SELECT 1 FROM seat_room_hold h WHERE h.room_id=r.id AND h.released_at IS NULL
                              AND h.starts_at<? AND h.ends_at>?)
            ORDER BY r.building, r.floor, r.room_number, r.name, r.id, s.label, s.id
            """, (rs,row) -> new Candidate(new Seat(rs.getString("id"), rs.getString("room_id"), rs.getString("name"),
                                      rs.getString("label"), rs.getString("outlet"), rs.getString("building"),
                                      rs.getObject("floor", Integer.class), rs.getString("room_number")),rs.getString("department")),
            (1 << (date.getDayOfWeek().getValue()-1)), dept, start, end, roomId, roomId, outlet, outlet, building, building, Timestamp.from(slot.end), Timestamp.from(slot.start),
            Timestamp.from(slot.end), Timestamp.from(slot.start))
            .stream().filter(row -> rights.allows("SEAT_BOOK",row.seat.roomId,row.department))
            .map(Candidate::seat).toList();
    }

    @Transactional
    public Reservation book(String user, String seatId, LocalDate date, Integer start, Integer end) {
        String dept = studentDepartment(user);
        if (seatId == null || seatId.isBlank()) throw bad("请选择座位");
        // The room row also serializes changes to its seats. Read the catalog in a fresh
        // statement after acquiring the lock, including when a concurrent edit just committed.
        var locked = jdbc.queryForList("""
            SELECT r.id FROM seat_room r JOIN seat_catalog s ON s.room_id=r.id WHERE s.id=? FOR UPDATE OF r
            """,String.class,seatId);
        if (locked.isEmpty()) throw missing();
        var rows = jdbc.query("""
            SELECT r.id, r.open_hour, r.close_hour, r.weekdays, r.department, (r.enabled AND s.enabled AND NOT r.retired AND NOT s.retired) AS enabled
            FROM seat_room r JOIN seat_catalog s ON s.room_id=r.id WHERE s.id=?
            """, (rs,n) -> new RoomLimits(rs.getString("id"),rs.getInt("open_hour"),rs.getInt("close_hour"),rs.getInt("weekdays"),
                                          rs.getString("department"),rs.getBoolean("enabled")), seatId);
        if (rows.isEmpty()) throw missing();
        var room = rows.getFirst();
        access.require(user,"SEAT_BOOK",room.id,room.department);
        if (room.department != null && !room.department.equals(dept)) throw forbidden();
        Instant now = clock.instant();
        Slot window = slot(date, start, end, now);
        if (!room.enabled || (room.weekdays & (1 << (date.getDayOfWeek().getValue()-1))) == 0 || start < room.open || end > room.close) throw conflict("座位已停用或所选时段未开放");
        roomOccupancy.requireRepairClear(room.id);
        if (roomOccupancy.overlaps(room.id,window.start,window.end))
            throw conflict("该时段整间教室已被占用，请选择其他时段或教室");
        Boolean occupied = jdbc.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_reservation WHERE seat_id=? AND missed_at IS NULL AND repair_ticket IS NULL AND starts_at<? AND ends_at>?)
            """, Boolean.class, seatId, Timestamp.from(window.end), Timestamp.from(window.start));
        if (Boolean.TRUE.equals(occupied)) throw conflict("该座位在所选时段已有预约");
        UUID id = UUID.randomUUID();
        jdbc.update("""
            INSERT INTO seat_reservation(id, seat_id, username, starts_at, ends_at, created_at)
            VALUES (?,?,?,?,?,?)
            """, id, seatId, user, Timestamp.from(window.start), Timestamp.from(window.end), Timestamp.from(now));
        audit.record(user,"BOOK","M1",id.toString(),seatId + " " + date + " " + start + "–" + end);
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

    private static SeatTime.CheckInWindow checkInWindow(ResultSet rs) throws SQLException {
        return SeatTime.checkInWindow(rs.getTimestamp("starts_at").toInstant(),
            rs.getTimestamp("created_at").toInstant(), rs.getTimestamp("ends_at").toInstant());
    }

    private Reservation mapReservation(ResultSet rs, int row) throws SQLException {
        ZonedDateTime start = rs.getTimestamp("starts_at").toInstant().atZone(CAMPUS_ZONE);
        ZonedDateTime end = rs.getTimestamp("ends_at").toInstant().atZone(CAMPUS_ZONE);
        UUID repairTicket = rs.getObject("repair_ticket", UUID.class);
        String status;
        if (repairTicket != null) status = "CANCELLED_REPAIR";
        else if (rs.getTimestamp("missed_at") != null) status = "MISSED";
        else if (rs.getTimestamp("checked_in_at") != null) status = "CHECKED_IN";
        else status = "RESERVED";
        return new Reservation(rs.getObject("id",UUID.class), rs.getString("reference"), rs.getString("seat_id"), rs.getString("room_id"),
            rs.getString("room_name"), rs.getString("label"), start.toLocalDate(), start.getHour(),
            end.toLocalDate().equals(start.toLocalDate()) ? end.getHour() : 24,
            status, repairTicket, rs.getString("repair_reference"), repairTicket == null ? null : "场地维修",
            rs.getString("building"), rs.getObject("floor", Integer.class), rs.getString("room_number"), checkInWindow(rs).deadline());
    }

    @Transactional
    public DoorCode displayCode(String user, String roomId) {
        List<Room> rooms = jdbc.query("""
            SELECT * FROM seat_room WHERE id=? AND enabled AND NOT retired FOR UPDATE
            """, this::mapRoom, roomId);
        if (rooms.isEmpty()) throw forbidden();
        Room room = rooms.getFirst();
        access.require(user,"ROOM_MANAGE",room.id,room.department);
        LocalDate day = clock.instant().atZone(CAMPUS_ZONE).toLocalDate();
        while (true) {
            var existing = jdbc.queryForList("SELECT code FROM seat_room_code WHERE room_id=? AND day=?",
                String.class, roomId, day);
            if (!existing.isEmpty()) return new DoorCode(roomId,room.name,day,existing.getFirst(),room.building,room.floor,room.roomNumber);
            String code = "%08X".formatted(random.nextInt());
            if (jdbc.update("INSERT INTO seat_room_code(room_id,day,code) VALUES (?,?,?) ON CONFLICT DO NOTHING",
                    roomId,day,code) == 1) return new DoorCode(roomId,room.name,day,code,room.building,room.floor,room.roomNumber);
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
            SELECT starts_at,ends_at,created_at,checked_in_at,missed_at,repair_ticket FROM seat_reservation WHERE id=? AND username=? FOR UPDATE
            """, (rs,n) -> {
                Timestamp checked = rs.getTimestamp("checked_in_at");
                return new Claim(checkInWindow(rs),
                    checked == null ? null : checked.toInstant(), rs.getTimestamp("missed_at") != null,
                    rs.getObject("repair_ticket") != null);
            },id,user);
        if (claim.repairCancelled) throw conflict("该预约已因场地维修取消");
        if (claim.missed) throw conflict("该预约已因未签到释放");
        if (claim.checkedInAt != null) return reservation(id);
        Instant now = clock.instant();
        if (now.isBefore(claim.window.opens())) throw conflict("签到时间未到");
        if (!now.isBefore(claim.window.deadline())) throw conflict("签到时间已截止");
        if (code == null || code.isBlank()) throw bad("请输入教室屏幕上的签到码");
        Boolean matches = jdbc.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_room_code WHERE room_id=? AND day=? AND code=?)
            """, Boolean.class,rooms.getFirst(), now.atZone(CAMPUS_ZONE).toLocalDate(), code.strip().toUpperCase(java.util.Locale.ROOT));
        if (!Boolean.TRUE.equals(matches)) throw bad("签到码有误，请核对当前教室屏幕");
        jdbc.update("UPDATE seat_reservation SET checked_in_at=? WHERE id=?",Timestamp.from(now),id);
        audit.record(user,"CHECK_IN","M1",id.toString(),rooms.getFirst());
        return reservation(id);
    }

    private static ResponseStatusException bad(String message) { return new ResponseStatusException(HttpStatus.BAD_REQUEST,message); }
    private static ResponseStatusException conflict(String message) { return new ResponseStatusException(HttpStatus.CONFLICT,message); }
    private static ResponseStatusException missing() { return new ResponseStatusException(HttpStatus.NOT_FOUND,"记录不存在或无权查看"); }
    private static ResponseStatusException forbidden() { return new ResponseStatusException(HttpStatus.FORBIDDEN,"当前账号无权操作该资源"); }
}
