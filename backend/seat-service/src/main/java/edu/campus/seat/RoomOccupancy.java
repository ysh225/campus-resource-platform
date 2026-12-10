package edu.campus.seat;

import edu.campus.contract.RoomDirectory;
import edu.campus.contract.SeatAllocations.Hold;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.util.List;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

@Service
public class RoomOccupancy implements RoomDirectory {
    private final JdbcTemplate db;
    private final Clock clock;

    RoomOccupancy(JdbcTemplate db, Clock clock) {
        this.db = db;
        this.clock = clock;
    }

    private RoomInfo map(ResultSet rs, int index) throws SQLException {
        return new RoomInfo(rs.getString("id"), rs.getString("name"), rs.getString("department"),
                rs.getInt("open_hour"), rs.getInt("close_hour"), SeatMaintenance.days(rs.getInt("weekdays")),
                rs.getBoolean("enabled") && !rs.getBoolean("retired"),
                rs.getString("building"), rs.getObject("floor",Integer.class), rs.getString("room_number"));
    }

    @Override public List<RoomInfo> catalog() {
        return db.query("SELECT * FROM seat_room ORDER BY building,floor,room_number,name,id", this::map);
    }

    @Override public RoomInfo room(String roomId) { return findRoom(roomId, false); }

    @Transactional(propagation = Propagation.MANDATORY)
    public RoomInfo lockRoom(String roomId) { return findRoom(roomId, true); }

    private RoomInfo findRoom(String id, boolean lock) {
        return db.query("SELECT * FROM seat_room WHERE id=?" + (lock ? " FOR UPDATE" : ""),this::map,id)
                .stream().findFirst().orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND,"教室不存在"));
    }

    void requireRepairClear(String roomId) {
        boolean blocked = Boolean.TRUE.equals(db.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_repair_block WHERE room_id=? AND released_at IS NULL)
            """, Boolean.class, roomId));
        if (blocked) throw conflict("教室维修中，验收通过后可重新预约");
    }

    boolean overlaps(String room, Instant start, Instant end) {
        return Boolean.TRUE.equals(db.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM seat_room_hold WHERE room_id=? AND released_at IS NULL
                               AND starts_at<? AND ends_at>?)
                """, Boolean.class, room, Timestamp.from(end), Timestamp.from(start)));
    }

    private record Receipt(boolean matches, String rejection) {}

    /** Both positive and negative outcomes belong to the caller's attempt; retries never re-adjudicate it. */
    @Transactional
    public String decideHold(String roomId, UUID application, Hold hold) {
        RoomInfo room = lockRoom(roomId);
        var start = Timestamp.from(hold.start());
        var end = Timestamp.from(hold.end());
        var deadline = Timestamp.from(hold.deadline());
        var receipt = db.query("""
                SELECT room_id=? AND application_id=? AND starts_at=? AND ends_at=? AND
                       applicant_department IS NOT DISTINCT FROM CAST(? AS text) AND reference=? AND deadline=? AS matches,
                       rejection FROM seat_hold_attempt WHERE attempt_id=?
                """, (r,n) -> new Receipt(r.getBoolean("matches"),r.getString("rejection")),
                roomId,application,start,end,hold.applicantDepartment(),hold.reference(),deadline,hold.attemptId());
        if (!receipt.isEmpty()) {
            if (!receipt.getFirst().matches()) throw conflict("审批命令与原请求不一致");
            return receipt.getFirst().rejection();
        }
        String rejection = null;
        try {
            registerHold(room,application,hold.start(),hold.end(),hold.applicantDepartment(),hold.reference(),hold.deadline());
        } catch (ResponseStatusException e) {
            if (!HttpStatus.CONFLICT.equals(e.getStatusCode())) throw e;
            rejection = e.getReason();
        }
        db.update("""
                INSERT INTO seat_hold_attempt(attempt_id,application_id,room_id,starts_at,ends_at,applicant_department,
                                              reference,deadline,rejection) VALUES (?,?,?,?,?,?,?,?,?)
                """,hold.attemptId(),application,roomId,start,end,hold.applicantDepartment(),hold.reference(),deadline,rejection);
        return rejection;
    }

    // Local domain entry point used in seat consistency tests without an upstream application.
    @Transactional(propagation = Propagation.MANDATORY)
    public void occupy(String roomId, UUID application, Instant start, Instant end) {
        RoomInfo room = lockRoom(roomId);
        registerHold(room,application,start,end,room.department(),null,null);
    }

    private void registerHold(RoomInfo room, UUID application, Instant start, Instant end, String department,
                              String reference, Instant deadline) {
        var matching = db.query("""
                SELECT room_id=? AND starts_at=? AND ends_at=? AND released_at IS NULL AS matches
                FROM seat_room_hold WHERE application_id=?
                """, (rs,n) -> rs.getBoolean("matches"),room.id(),Timestamp.from(start),Timestamp.from(end),application);
        if (!matching.isEmpty()) {
            if (matching.getFirst()) return;
            throw conflict("该申请已有其他占用记录，请刷新审批状态");
        }
        if (cancelled("APPLICATION", application)) throw conflict("该申请已撤销");
        if (deadline != null && (!clock.instant().isBefore(deadline) || !clock.instant().isBefore(start))) {
            throw conflict("申请的审批期限已到");
        }
        if (room.department() != null && !room.department().equals(department)) {
            throw conflict("教室已调整院系开放范围，申请人已无权使用该教室");
        }
        var day = start.atZone(SeatTime.CAMPUS_ZONE).toLocalDate().atStartOfDay(SeatTime.CAMPUS_ZONE);
        if (!start.isBefore(end) || !room.enabled() || !room.weekdays().contains(day.getDayOfWeek().getValue())
                || start.isBefore(day.plusHours(room.openHour()).toInstant())
                || end.isAfter(day.plusHours(room.closeHour()).toInstant())) {
            throw conflict("教室已停用或申请时段超出开放范围");
        }
        requireRepairClear(room.id());
        if (overlaps(room.id(),start,end)) throw conflict("该时段已有整间教室占用");
        if (Boolean.TRUE.equals(db.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
                    WHERE s.room_id=? AND b.missed_at IS NULL AND b.repair_ticket IS NULL AND b.starts_at<? AND b.ends_at>?)
                """, Boolean.class,room.id(),Timestamp.from(end),Timestamp.from(start)))) {
            throw conflict("该时段已有个人座位预约，无法占用整间教室");
        }
        db.update("""
                INSERT INTO seat_room_hold(application_id,room_id,starts_at,ends_at,registered_at,reference)
                VALUES (?,?,?,?,?,?)
                """,application,room.id(),Timestamp.from(start),Timestamp.from(end),Timestamp.from(clock.instant()),reference);
    }

    @Transactional
    public void release(String roomId, UUID application) {
        lockRoom(roomId);
        fence("APPLICATION",application,roomId);
        db.update("""
                UPDATE seat_room_hold SET released_at=? WHERE room_id=? AND application_id=? AND released_at IS NULL
                """, Timestamp.from(clock.instant()),roomId,application);
    }

    void fence(String kind, UUID source, String roomId) {
        db.update("INSERT INTO seat_cancelled_source(kind,source_id,room_id) VALUES (?,?,?) ON CONFLICT DO NOTHING",
                kind,source,roomId);
    }

    boolean cancelled(String kind, UUID source) {
        return Boolean.TRUE.equals(db.queryForObject(
                "SELECT EXISTS (SELECT 1 FROM seat_cancelled_source WHERE kind=? AND source_id=?)",
                Boolean.class,kind,source));
    }

    private static ResponseStatusException conflict(String message) {
        return new ResponseStatusException(HttpStatus.CONFLICT, message);
    }
}
