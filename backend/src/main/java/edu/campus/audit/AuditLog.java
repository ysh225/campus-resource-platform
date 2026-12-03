package edu.campus.audit;

import java.time.Instant;
import java.util.List;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

@Service
public class AuditLog {
    public record Entry(long sequence, Instant occurredAt, String actor, String action, String type,
                        String id, String detail) {}

    private final JdbcTemplate db;
    public AuditLog(JdbcTemplate db) { this.db = db; }

    public void record(String actor, String action, String type, String id, String detail) {
        db.update("INSERT INTO audit_event(actor,action,resource_type,resource_id,detail) VALUES (?,?,?,?,?)",
                actor, action, type, id, detail);
    }

    List<Entry> recent(String type, String id) {
        return db.query("""
            SELECT * FROM audit_event
            WHERE (CAST(? AS text) IS NULL OR resource_type = ?)
              AND (CAST(? AS text) IS NULL OR resource_id = ?)
            ORDER BY sequence DESC LIMIT 100
            """, (r, i) -> new Entry(r.getLong("sequence"), r.getTimestamp("occurred_at").toInstant(),
                r.getString("actor"), r.getString("action"), r.getString("resource_type"),
                r.getString("resource_id"), r.getString("detail")), type, type, id, id);
    }
}
