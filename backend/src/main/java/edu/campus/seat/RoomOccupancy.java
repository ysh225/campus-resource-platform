package edu.campus.seat;

import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.util.List;
import java.util.UUID;

/** Seat-authoritative room inventory for whole-room application approvals. */
@Service
public class RoomOccupancy {
    public record RoomInfo(
            String id,
            String name,
            String department,
            int openHour,
            int closeHour,
            List<Integer> weekdays,
            boolean enabled,
            String building,
            Integer floor,
            String roomNumber) {}

    private final JdbcTemplate db;
    private final Clock clock;

    RoomOccupancy(JdbcTemplate db, Clock clock) {
        this.db = db;
        this.clock = clock;
    }

    private RoomInfo map(ResultSet rs, int index) throws SQLException {
        return new RoomInfo(
                rs.getString("id"),
                rs.getString("name"),
                rs.getString("department"),
                rs.getInt("open_hour"),
                rs.getInt("close_hour"),
                SeatMaintenance.days(rs.getInt("weekdays")),
                rs.getBoolean("enabled") && !rs.getBoolean("retired"),
                rs.getString("building"),
                rs.getObject("floor", Integer.class),
                rs.getString("room_number"));
    }

    public List<RoomInfo> catalog() {
        // The approval history can still include rooms which have since been archived.
        return db.query("SELECT * FROM seat_room ORDER BY building,floor,room_number,name,id", this::map);
    }

    @Transactional(propagation = Propagation.MANDATORY)
    public RoomInfo lockRoom(String roomId) {
        return db.query("SELECT * FROM seat_room WHERE id=? FOR UPDATE", this::map, roomId).stream()
                .findFirst()
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "教室不存在"));
    }

    void requireRepairClear(String roomId) {
        boolean blocked = Boolean.TRUE.equals(db.queryForObject("""
            SELECT EXISTS (SELECT 1 FROM seat_repair_block WHERE room_id=? AND released_at IS NULL)
            """, Boolean.class, roomId));
        if (blocked) throw conflict("教室维修中，验收通过后可重新预约");
    }

    boolean overlaps(String room, Instant start, Instant end) {
        return Boolean.TRUE.equals(
                db.queryForObject(
                        """
SELECT EXISTS (SELECT 1 FROM seat_room_hold WHERE room_id=? AND released_at IS NULL
               AND starts_at<? AND ends_at>?)
""",
                        Boolean.class,
                        room,
                        Timestamp.from(end),
                        Timestamp.from(start)));
    }

    @Transactional(propagation = Propagation.MANDATORY)
    public void occupy(String roomId, UUID application, Instant start, Instant end) {
        RoomInfo room = lockRoom(roomId);
        var day =
                start.atZone(SeatTime.CAMPUS_ZONE).toLocalDate().atStartOfDay(SeatTime.CAMPUS_ZONE);
        if (!start.isBefore(end)
                || !room.enabled()
                || !room.weekdays().contains(day.getDayOfWeek().getValue())
                || start.isBefore(day.plusHours(room.openHour()).toInstant())
                || end.isAfter(day.plusHours(room.closeHour()).toInstant())) {
            throw conflict("教室已停用或申请时段超出开放范围");
        }

        var matching =
                db.query(
                        """
SELECT room_id=? AND starts_at=? AND ends_at=? AND released_at IS NULL AS matches
FROM seat_room_hold WHERE application_id=?
""",
                        (rs, n) -> rs.getBoolean("matches"),
                        roomId,
                        Timestamp.from(start),
                        Timestamp.from(end),
                        application);
        if (!matching.isEmpty()) {
            if (matching.getFirst()) return;
            throw conflict("该申请已有其他占用记录，请刷新审批状态");
        }

        requireRepairClear(roomId);
        if (overlaps(roomId, start, end)) throw conflict("该时段已有整间教室占用");
        boolean booked =
                Boolean.TRUE.equals(
                        db.queryForObject(
                                """
SELECT EXISTS (SELECT 1 FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
               WHERE s.room_id=? AND b.missed_at IS NULL AND b.repair_ticket IS NULL AND b.starts_at<? AND b.ends_at>?)
""",
                                Boolean.class,
                                roomId,
                                Timestamp.from(end),
                                Timestamp.from(start)));
        if (booked) throw conflict("该时段已有个人座位预约，无法占用整间教室");

        db.update(
                "INSERT INTO seat_room_hold(application_id,room_id,starts_at,ends_at,registered_at)"
                    + " VALUES (?,?,?,?,?)",
                application,
                roomId,
                Timestamp.from(start),
                Timestamp.from(end),
                Timestamp.from(clock.instant()));
    }

    @Transactional(propagation = Propagation.MANDATORY)
    public void release(String roomId, UUID application) {
        lockRoom(roomId);
        db.update(
                "UPDATE seat_room_hold SET released_at=? WHERE room_id=? AND application_id=? AND"
                    + " released_at IS NULL",
                Timestamp.from(clock.instant()),
                roomId,
                application);
    }

    private static ResponseStatusException conflict(String message) {
        return new ResponseStatusException(HttpStatus.CONFLICT, message);
    }
}
