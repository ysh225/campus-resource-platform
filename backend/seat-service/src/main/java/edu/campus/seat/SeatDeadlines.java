package edu.campus.seat;

import edu.campus.audit.AuditLog;
import edu.campus.notification.Notifications;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.format.DateTimeFormatter;
import java.util.List;
import java.util.UUID;

@Service
public class SeatDeadlines {
    private record Due(UUID id, String room) {}

    private final JdbcTemplate db;
    private final Clock clock;
    private final TransactionTemplate tx;
    private final Notifications notifications;
    private final AuditLog audit;

    SeatDeadlines(
            JdbcTemplate db,
            Clock clock,
            TransactionTemplate tx,
            Notifications notifications,
            AuditLog audit) {
        this.db = db;
        this.clock = clock;
        this.tx = tx;
        this.notifications = notifications;
        this.audit = audit;
    }

    public int processDue() {
        Instant now = clock.instant();
        List<Due> due =
                db.query(
                        """
SELECT b.id,s.room_id FROM seat_reservation b JOIN seat_catalog s ON s.id=b.seat_id
WHERE b.checked_in_at IS NULL AND b.missed_at IS NULL AND b.repair_ticket IS NULL AND (
    b.ends_at<=? OR GREATEST(b.starts_at,b.created_at)<=?
     OR (GREATEST(b.starts_at,b.created_at)<=? AND b.late_reminded_at IS NULL)
     OR (b.starts_at>? AND b.starts_at<=? AND b.prior_reminded_at IS NULL))
ORDER BY b.starts_at,b.id LIMIT 256
""",
                        (rs, n) -> new Due(rs.getObject("id", UUID.class), rs.getString("room_id")),
                        time(now),
                        time(now.minus(SeatTime.CHECK_IN_WINDOW)),
                        time(now.minusSeconds(600)),
                        time(now),
                        time(now.plusSeconds(900)));
        int handled = 0;
        for (Due item : due) {
            if (Boolean.TRUE.equals(tx.execute(status -> process(item)))) handled++;
        }
        return handled;
    }

    private boolean process(Due due) {
        db.queryForList("SELECT id FROM seat_room WHERE id=? FOR UPDATE", String.class, due.room);
        var pending =
                db.queryForList(
                        """
SELECT b.username,b.starts_at,b.ends_at,b.created_at,b.prior_reminded_at,b.late_reminded_at,r.name,s.label
FROM seat_reservation b JOIN seat_catalog s ON b.seat_id=s.id JOIN seat_room r ON s.room_id=r.id
WHERE b.id=? AND b.checked_in_at IS NULL AND b.missed_at IS NULL AND b.repair_ticket IS NULL FOR UPDATE OF b
""",
                        due.id);
        if (pending.isEmpty()) return false;
        var row = pending.getFirst();
        Instant now = clock.instant();
        Instant start = ((Timestamp) row.get("starts_at")).toInstant();
        var window = SeatTime.checkInWindow(start, ((Timestamp) row.get("created_at")).toInstant(),
                ((Timestamp) row.get("ends_at")).toInstant());
        Duration elapsed = Duration.between(window.opens(), now);
        String topic, title, body;
        if (!now.isBefore(window.deadline())) {
            topic = "missed";
            title = "预约已因未签到释放";
            body = "本次未在签到窗口内签到，座位已释放，已记一次违约。";
            db.update("UPDATE seat_reservation SET missed_at=? WHERE id=?", time(now), due.id);
            audit.record("system", "NO_SHOW", "M1", due.id.toString(), due.room);
        } else if (elapsed.compareTo(Duration.ofMinutes(10)) >= 0
                && row.get("late_reminded_at") == null) {
            topic = "late";
            title = "请尽快签到";
            String cutoff = window.deadline().atZone(SeatTime.CAMPUS_ZONE)
                    .format(DateTimeFormatter.ofPattern("HH:mm:ss"));
            body = "请在 " + cutoff + " 前签到。";
            db.update(
                    "UPDATE seat_reservation SET late_reminded_at=? WHERE id=?", time(now), due.id);
        } else if (elapsed.isNegative()
                && elapsed.compareTo(Duration.ofMinutes(-15)) >= 0
                && row.get("prior_reminded_at") == null) {
            topic = "prior";
            title = "座位预约即将开始";
            body = "请按预约时间前往教室并签到。";
            db.update(
                    "UPDATE seat_reservation SET prior_reminded_at=? WHERE id=?",
                    time(now),
                    due.id);
        } else {
            return false;
        }
        String details =
                row.get("name")
                        + " · "
                        + row.get("label")
                        + " "
                        + start.atZone(SeatTime.CAMPUS_ZONE).toLocalDateTime();
        notifications.enqueue(
                "M1:" + due.id + ":" + topic,
                (String) row.get("username"),
                title,
                details + "。" + body);
        return true;
    }

    private static Timestamp time(Instant value) {
        return Timestamp.from(value);
    }
}
