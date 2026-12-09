package edu.campus.audit;

import java.time.Instant;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

@Service
public class AuditLog {
    public record Entry(long sequence, Instant occurredAt, String actor, String actorName, String action,
                        String type, String id, String reference, String resourceLabel, String detail) {}
    private record Target(String type, String id) {}
    private static final Pattern PUBLIC_REFERENCE = Pattern.compile("(?:ZW|JS|BX)-[0-9]{6,19}", Pattern.CASE_INSENSITIVE);

    private final JdbcTemplate db;
    public AuditLog(JdbcTemplate db) { this.db = db; }

    public void record(String actor, String action, String type, String id, String detail) {
        db.update("INSERT INTO audit_event(actor,action,resource_type,resource_id,detail) VALUES (?,?,?,?,?)",
                actor, action, type, id, detail);
    }

    List<Entry> recent(String type, String id) {
        // Translate a user-facing number once; the audit table retains its indexed original key.
        if (id != null && PUBLIC_REFERENCE.matcher(id).matches()) {
            var matches = db.query("""
                    SELECT resource_type,id FROM campus_business_reference
                    WHERE reference=? AND (CAST(? AS text) IS NULL OR resource_type=?)
                    """, (r,n) -> new Target(r.getString("resource_type"), r.getString("id")),
                    id.toUpperCase(Locale.ROOT), type, type);
            if (!matches.isEmpty()) {
                var target = matches.getFirst();
                type = target.type();
                id = target.id();
            }
        }

        return db.query("""
            WITH recent AS MATERIALIZED (
                SELECT * FROM audit_event
                WHERE (CAST(? AS text) IS NULL OR resource_type=?)
                  AND (CAST(? AS text) IS NULL OR resource_id=?)
                ORDER BY sequence DESC LIMIT 100
            )
            SELECT e.*, b.reference,
                   CASE WHEN e.actor='system' THEN '系统' ELSE actor.display_name END AS actor_name,
                   coalesce(room.name,seat_room.name || ' · ' || seat.label, account.display_name,role.display_name,role.name,
                            CASE WHEN e.resource_type='SETTINGS' AND e.resource_id='seat.maxHours'
                                 THEN '单次预约时长' END) AS resource_label
            FROM recent e
            LEFT JOIN campus_business_reference b ON b.resource_type=e.resource_type
                 AND b.id=CASE WHEN e.resource_type IN ('M1','ROOM_APPLICATION','REPAIR')
                               AND pg_input_is_valid(e.resource_id,'uuid') THEN e.resource_id::uuid END
            LEFT JOIN identity_account actor ON actor.username=e.actor
            LEFT JOIN seat_room room ON e.resource_type='ROOM' AND room.id=e.resource_id
            LEFT JOIN seat_catalog seat ON e.resource_type='SEAT' AND seat.id=e.resource_id
            LEFT JOIN seat_room ON seat_room.id=seat.room_id
            LEFT JOIN identity_account account ON e.resource_type='ACCOUNT' AND account.username=e.resource_id
            LEFT JOIN access_role role ON e.resource_type='ROLE' AND role.name=e.resource_id
            ORDER BY e.sequence DESC
            """, (r, i) -> new Entry(r.getLong("sequence"), r.getTimestamp("occurred_at").toInstant(),
                r.getString("actor"), r.getString("actor_name"), r.getString("action"), r.getString("resource_type"),
                r.getString("resource_id"), r.getString("reference"), r.getString("resource_label"),
                r.getString("detail")), type, type, id, id);
    }
}
