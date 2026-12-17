package edu.campus.seat;

import edu.campus.audit.AuditLog;
import edu.campus.contract.SeatAllocations;
import edu.campus.notification.Notifications;

import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.util.UUID;
import java.util.List;

import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

/** Owns closures and their affected bookings in a single seat-service transaction. */
@Service
public class RoomRepairs {
    private record Booking(UUID id, String user, String label, Instant start, Instant end,
                           boolean checkedIn) {}

    private final JdbcTemplate db;
    private final RoomOccupancy rooms;
    private final Notifications mail;
    private final AuditLog audit;
    private final Clock clock;

    RoomRepairs(JdbcTemplate db, RoomOccupancy rooms, Notifications mail, AuditLog audit, Clock clock) {
        this.db = db;
        this.rooms = rooms;
        this.mail = mail;
        this.audit = audit;
        this.clock = clock;
    }

    @Transactional
    public void start(String roomId, UUID ticket, String actor) {
        start(roomId,ticket,actor,null);
    }

    @Transactional
    public List<UUID> start(String roomId, UUID ticket, String actor, String reference) {
        lockTicket(ticket);
        var room = rooms.lockRoom(roomId);
        var now = Timestamp.from(clock.instant());
        if (rooms.cancelled("REPAIR", ticket)) return affectedApplications(ticket);
        int inserted = db.update("""
            INSERT INTO seat_repair_block(ticket_id,room_id,blocked_at,reference) VALUES (?,?,?,?)
            ON CONFLICT (ticket_id) DO NOTHING
            """, ticket, roomId, now, reference);
        if (inserted == 0) {
            String existingRoom = db.queryForObject(
                    "SELECT room_id FROM seat_repair_block WHERE ticket_id=?", String.class, ticket);
            if (!roomId.equals(existingRoom)) {
                throw new ResponseStatusException(HttpStatus.CONFLICT, "该工单已关联其他教室");
            }
            return affectedApplications(ticket);
        }
        db.update("""
                INSERT INTO seat_repair_affected_application(ticket_id,application_id)
                SELECT ?, application_id FROM seat_room_hold WHERE room_id=? AND released_at IS NULL AND ends_at>?
                """,ticket,roomId,now);
        audit.record(actor, "ROOM_BLOCKED", "REPAIR", ticket.toString(), roomId + " " + now.toInstant());
        var affected = db.query("""
            SELECT b.id,b.username,s.label,b.starts_at,b.ends_at,b.checked_in_at
            FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
            WHERE s.room_id=? AND b.ends_at>? AND b.missed_at IS NULL AND b.repair_ticket IS NULL
            AND (b.checked_in_at IS NOT NULL OR GREATEST(b.starts_at,b.created_at)>?)
            ORDER BY b.id FOR UPDATE OF b
            """, (rs, n) -> new Booking(rs.getObject("id", UUID.class), rs.getString("username"),
                rs.getString("label"), rs.getTimestamp("starts_at").toInstant(),
                rs.getTimestamp("ends_at").toInstant(), rs.getTimestamp("checked_in_at") != null),
            roomId, now, Timestamp.from(now.toInstant().minus(SeatTime.CHECK_IN_WINDOW)));
        for (Booking booking : affected) {
            String detail = room.name() + " · " + booking.label() + " · "
                    + booking.start().atZone(SeatTime.CAMPUS_ZONE).toLocalDateTime() + " 至 "
                    + booking.end().atZone(SeatTime.CAMPUS_ZONE).toLocalTime()
                    + "。" + (reference == null ? "" : "维修工单 " + reference + "。");
            String key = "M3:" + ticket + ":seat:" + booking.id();
            if (booking.checkedIn()) {
                mail.enqueue(key, booking.user(), "已签到教室开始维修", detail + "请配合现场安排，签到记录保留。");
            } else {
                db.update("UPDATE seat_reservation SET repair_ticket=?,repair_cancelled_at=? WHERE id=?",
                        ticket, now, booking.id());
                String interval = booking.start() + "–" + booking.end();
                audit.record(actor, "CANCEL_FOR_REPAIR", "M1", booking.id().toString(),
                        "场地维修 " + roomId + " " + interval + " 工单 " + ticket);
                audit.record(actor, "SEAT_CANCELLED", "REPAIR", ticket.toString(),
                        roomId + " " + booking.id() + " " + interval);
                mail.enqueue(key, booking.user(), "座位预约因场地维修已取消", detail + "此次取消免记违约，可另选教室。");
            }
        }
        return affectedApplications(ticket);
    }

    private List<UUID> affectedApplications(UUID ticket) {
        return db.queryForList(
                "SELECT application_id FROM seat_repair_affected_application WHERE ticket_id=? ORDER BY application_id",
                UUID.class,ticket);
    }

    @Transactional
    public void release(String roomId, UUID ticket, String actor) {
        lockTicket(ticket);
        rooms.lockRoom(roomId);
        rooms.fence("REPAIR",ticket,roomId);
        var now = clock.instant();
        int released = db.update("""
            UPDATE seat_repair_block SET released_at=?
            WHERE ticket_id=? AND room_id=? AND released_at IS NULL
            """, Timestamp.from(now), ticket, roomId);
        if (released == 1) {
            audit.record(actor, "ROOM_RELEASED", "REPAIR", ticket.toString(), roomId + " " + now);
        }
    }

    @Transactional
    public SeatAllocations.RepairReceipt receipt(String roomId, UUID ticket) {
        lockTicket(ticket);
        rooms.lockRoom(roomId);
        var block = db.query("""
                SELECT room_id,blocked_at,released_at FROM seat_repair_block WHERE ticket_id=?
                """, (rs, n) -> new Object[] {
                    rs.getString("room_id"),
                    rs.getTimestamp("blocked_at").toInstant(),
                    rs.getTimestamp("released_at") == null ? null : rs.getTimestamp("released_at").toInstant()
                }, ticket).stream().findFirst().orElse(null);
        var applications = block == null
                ? List.<UUID>of()
                : db.queryForList("""
                    SELECT application_id FROM seat_repair_affected_application
                    WHERE ticket_id=? ORDER BY application_id
                    """, UUID.class, ticket);
        return new SeatAllocations.RepairReceipt(
                ticket,
                roomId,
                block == null ? null : (String) block[0],
                block != null,
                block == null ? null : (Instant) block[1],
                block == null ? null : (Instant) block[2],
                applications,
                rooms.cancelled("REPAIR", ticket));
    }

    private void lockTicket(UUID ticket) {
        db.query("SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", rs -> { }, ticket.toString());
    }
}
