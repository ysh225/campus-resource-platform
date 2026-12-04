package edu.campus.approval;

import edu.campus.identity.AccessRules;
import edu.campus.notification.Notifications;
import java.sql.Timestamp;
import java.time.Clock;
import java.util.LinkedHashSet;
import java.util.UUID;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

@Service
public class ApprovalRepairNotices {
    private record ApprovedUse(UUID application, String applicant) {}

    private final JdbcTemplate db;
    private final Clock clock;
    private final AccessRules access;
    private final Notifications notifications;

    ApprovalRepairNotices(JdbcTemplate db, Clock clock, AccessRules access, Notifications notifications) {
        this.db = db;
        this.clock = clock;
        this.access = access;
        this.notifications = notifications;
    }

    /** Called by the repair workflow while holding the same room lock as final approval. */
    @Transactional(propagation = Propagation.MANDATORY)
    public void notifyAffected(String roomId, UUID ticket) {
        var affected = db.query("""
                SELECT id,applicant FROM room_application
                WHERE room_id=? AND status='APPROVED' AND ends_at>?
                ORDER BY starts_at,id
                """, (row, index) -> new ApprovedUse(row.getObject("id", UUID.class), row.getString("applicant")),
                roomId, Timestamp.from(clock.instant()));
        if (affected.isEmpty()) return;
        String department = db.queryForObject("SELECT department FROM seat_room WHERE id=?", String.class, roomId);
        var managers = access.usersWith("VENUE_APPROVE", roomId, department);
        for (var use : affected) {
            var recipients = new LinkedHashSet<>(managers);
            recipients.add(use.applicant());
            for (String username : recipients) {
                notifications.enqueue("M3:" + ticket + ":ROOM_APPLICATION:" + use.application(), username,
                        "已批准的教室预约遇到维修",
                        "教室 " + roomId + " 已进入维修。原批准时段保留，请协调使用安排。申请编号 "
                                + use.application() + "，维修工单 " + ticket + "。");
            }
        }
    }
}
