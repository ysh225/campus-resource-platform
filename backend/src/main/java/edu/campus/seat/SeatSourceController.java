package edu.campus.seat;

import edu.campus.identity.AccessRules;
import java.security.Principal;
import java.sql.Timestamp;
import java.time.Instant;
import java.time.LocalDate;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/api/operations")
class SeatSourceController {
    record Source(String source, UUID sourceId, String reference, String action, Instant startAt, Instant endAt, Instant changedAt) {}
    private record Room(String id, String department) {}

    private final JdbcTemplate db;
    private final AccessRules access;

    SeatSourceController(JdbcTemplate db, AccessRules access) {
        this.db = db;
        this.access = access;
    }

    @GetMapping("/seat-sources")
    @Transactional(readOnly = true)
    List<Source> sources(Principal principal, @RequestParam String seatId, @RequestParam LocalDate date) {
        var rights = access.snapshot(principal.getName());
        if (!rights.has("OPERATIONS_READ")) throw new ResponseStatusException(HttpStatus.FORBIDDEN, "需要运营查看权限");
        Room room = db.query("""
                SELECT r.id,r.department FROM seat_catalog s JOIN seat_room r ON r.id=s.room_id WHERE s.id=?
                """, (r, n) -> new Room(r.getString("id"), r.getString("department")), seatId).stream()
                .filter(r -> rights.allows("OPERATIONS_READ",r.id(),r.department())).findFirst()
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "在授权范围内找不到这个座位编号"));

        var day = date.atStartOfDay(SeatTime.CAMPUS_ZONE);
        var from = Timestamp.from(day.toInstant());
        var until = Timestamp.from(day.plusDays(1).toInstant());
        return db.query("""
                SELECT * FROM (
                    SELECT 'M1' AS source, id, reference, CASE WHEN repair_ticket IS NOT NULL THEN 'CANCELLED_REPAIR'
                           WHEN missed_at IS NOT NULL THEN 'MISSED' WHEN checked_in_at IS NOT NULL THEN 'CHECKED_IN'
                           ELSE 'RESERVED' END AS action, starts_at, ends_at,
                           COALESCE(repair_cancelled_at,missed_at,checked_in_at,created_at) AS changed_at
                    FROM seat_reservation WHERE seat_id=? AND starts_at<? AND ends_at>?
                    UNION ALL
                    SELECT 'M2',h.application_id,a.reference,CASE WHEN released_at IS NULL THEN 'APPROVED' ELSE 'RELEASED' END,
                           h.starts_at,h.ends_at,COALESCE(h.released_at,h.registered_at)
                    FROM seat_room_hold h LEFT JOIN room_application a ON a.id=h.application_id
                    WHERE h.room_id=? AND h.starts_at<? AND h.ends_at>?
                    UNION ALL
                    SELECT 'M3',b.ticket_id,t.reference,CASE WHEN released_at IS NULL THEN 'REPAIR_BLOCKED' ELSE 'RELEASED' END,
                           blocked_at,released_at,COALESCE(released_at,blocked_at)
                    FROM seat_repair_block b LEFT JOIN repair_order t ON t.id=b.ticket_id
                    WHERE b.room_id=? AND blocked_at<?
                           AND (released_at IS NULL OR released_at>? OR blocked_at>=?)
                ) history ORDER BY changed_at DESC,source,id
                """, (r, n) -> {
                    Timestamp end = r.getTimestamp("ends_at");
                    return new Source(r.getString("source"),r.getObject("id",UUID.class),r.getString("reference"),
                            r.getString("action"),
                            r.getTimestamp("starts_at").toInstant(),end == null ? null : end.toInstant(),
                            r.getTimestamp("changed_at").toInstant());
                }, seatId, until, from, room.id(), until, from, room.id(), until, from, from);
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String, String>> error(ResponseStatusException e) {
        return ResponseEntity.status(e.getStatusCode())
                .body(Map.of("message", e.getReason()));
    }
}
