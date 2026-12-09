package edu.campus.repair;

import edu.campus.audit.AuditLog;
import edu.campus.notification.Notifications;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.Collection;
import java.util.List;
import java.util.UUID;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

@Component
class RepairHistory {
    record Step(String action, String actor, Instant at, String note) {}

    private final JdbcTemplate db;
    private final AuditLog audit;
    private final Notifications mail;

    RepairHistory(JdbcTemplate db, AuditLog audit, Notifications mail) {
        this.db = db;
        this.audit = audit;
        this.mail = mail;
    }

    long record(UUID id, String action, String actor, Instant at, String note) {
        long seq = db.queryForObject("""
                INSERT INTO repair_step(order_id,action,actor,occurred_at,note)
                VALUES (?,?,?,?,?) RETURNING seq
                """, Long.class, id, action, actor, Timestamp.from(at), note);
        audit.record(actor, action, "REPAIR", id.toString(), note);
        return seq;
    }

    void notify(UUID id, String reference, String event, Collection<String> recipients, String subject, String detail) {
        for (String recipient : recipients) {
            mail.enqueue("repair:" + id + ":" + event, recipient, subject, "工单 " + reference + " · " + detail);
        }
    }

    List<Step> steps(UUID id) {
        return db.query("""
                SELECT action,actor,occurred_at,note FROM repair_step WHERE order_id=? ORDER BY seq
                """, (r, n) -> new Step(r.getString("action"), r.getString("actor"),
                        r.getTimestamp("occurred_at").toInstant(), r.getString("note")), id);
    }
}
