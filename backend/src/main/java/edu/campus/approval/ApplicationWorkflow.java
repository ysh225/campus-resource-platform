package edu.campus.approval;

import edu.campus.audit.AuditLog;
import edu.campus.identity.AccessRules;
import edu.campus.identity.IdentityAccounts;
import edu.campus.notification.Notifications;
import edu.campus.seat.RoomOccupancy;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.*;

@Service
public class ApplicationWorkflow {
    static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    record Submission(
            String roomId, LocalDate date, Integer startHour, Integer endHour, String purpose) {}

    record Decision(String decision, String reason) {}

    record Step(String action, String actor, Instant at, String reason) {}

    record View(
            UUID id,
            String reference,
            String roomId,
            String roomName,
            String building,
            Integer floor,
            String roomNumber,
            String applicant,
            String department,
            LocalDate date,
            int startHour,
            int endHour,
            String purpose,
            String status,
            Instant deadline,
            String reason,
            boolean canReview,
            List<Step> steps) {}

    record RoomChoice(String id, String name, String building, Integer floor, String roomNumber) {}

    private record Row(
            UUID id,
            String reference,
            String room,
            String name,
            String building,
            Integer floor,
            String roomNumber,
            String user,
            String dept,
            Instant start,
            Instant end,
            String purpose,
            String status,
            Instant deadline,
            String reason) {
        boolean pending() {
            return status.equals("DEPT_PENDING") || status.equals("VENUE_PENDING");
        }
    }

    private final JdbcTemplate db;
    private final IdentityAccounts accounts;
    private final AccessRules rules;
    private final RoomOccupancy rooms;
    private final AuditLog audit;
    private final Notifications mail;
    private final Clock clock;
    private final Duration timeout;

    ApplicationWorkflow(
            JdbcTemplate db,
            IdentityAccounts accounts,
            AccessRules rules,
            RoomOccupancy rooms,
            AuditLog audit,
            Notifications mail,
            Clock clock,
            @Value("${CAMPUS_APPROVAL_TIMEOUT_MINUTES:1440}") long minutes) {
        if (minutes < 1 || minutes > 525600)
            throw new IllegalArgumentException("审批期限须为 1 至 525600 分钟");
        this.db = db;
        this.accounts = accounts;
        this.rules = rules;
        this.rooms = rooms;
        this.audit = audit;
        this.mail = mail;
        this.clock = clock;
        this.timeout = Duration.ofMinutes(minutes);
    }

    List<RoomChoice> choices(String user) {
        var actor = accounts.requireAccount(user);
        var rights = rules.snapshot(user);
        return rooms.catalog().stream()
                .filter(room -> room.enabled() && canApply(rights, actor.department(), room))
                .map(room -> new RoomChoice(
                        room.id(), room.name(), room.building(), room.floor(), room.roomNumber()))
                .toList();
    }

    private static boolean canApply(
            AccessRules.Snapshot rights, String department, RoomOccupancy.RoomInfo room) {
        return (room.department() == null || room.department().equals(department))
                && rights.allows("ROOM_APPLY", room.id(), room.department());
    }

    @Transactional
    public View submit(String user, Submission form) {
        if (!rules.has(user, "ROOM_APPLY")) throw forbidden();
        if (form == null
                || form.roomId() == null
                || form.roomId().isBlank()
                || form.date() == null
                || form.startHour() == null
                || form.endHour() == null
                || form.startHour() < 0
                || form.endHour() > 24
                || form.startHour() >= form.endHour()) throw bad("请选择教室和有效的整点时段");
        String purpose = text(form.purpose(), true, "请填写使用用途（最多 500 字）");
        var actor = accounts.requireAccount(user);
        var room = rooms.lockRoom(form.roomId());
        if (!canApply(rules.snapshot(user), actor.department(), room)) throw forbidden();
        if (!room.enabled()
                || !room.weekdays().contains(form.date().getDayOfWeek().getValue())
                || form.startHour() < room.openHour()
                || form.endHour() > room.closeHour()) throw bad("申请时段超出教室开放范围");
        Instant now = clock.instant();
        Instant start = form.date().atStartOfDay(ZONE).plusHours(form.startHour()).toInstant();
        Instant end = form.date().atStartOfDay(ZONE).plusHours(form.endHour()).toInstant();
        if (!start.isAfter(now)) throw bad("请在使用开始前提交申请");
        Instant deadline = now.plus(timeout);
        if (start.isBefore(deadline)) deadline = start;
        UUID id = UUID.randomUUID();
        db.update(
                """
INSERT INTO room_application(id,room_id,room_name,building,floor,room_number,applicant,department,
    starts_at,ends_at,purpose,submitted_at,deadline,status)
VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,'DEPT_PENDING')
""",
                id,
                room.id(),
                room.name(),
                room.building(),
                room.floor(),
                room.roomNumber(),
                user,
                actor.department(),
                Timestamp.from(start),
                Timestamp.from(end),
                purpose,
                Timestamp.from(now),
                Timestamp.from(deadline));
        event(id, "SUBMITTED", user, now, "");
        return view(row(id, false), false, room);
    }

    List<View> list(String user) {
        var rights = rules.snapshot(user);
        boolean reviewer = rights.has("DEPT_APPROVE") || rights.has("VENUE_APPROVE");
        var reviewRooms = new HashMap<String, RoomOccupancy.RoomInfo>();
        for (var room : rooms.catalog()) reviewRooms.put(room.id(), room);
        var result = new ArrayList<View>();
        for (Row row :
                db.query(
                        "SELECT * FROM room_application WHERE applicant=? OR ? ORDER BY"
                                + " submitted_at DESC,id",
                        this::map,
                        user,
                        reviewer)) {
            var room = reviewRooms.get(row.room());
            boolean dept = rights.allows("DEPT_APPROVE", row.room(), row.dept());
            boolean venue =
                    room != null && rights.allows("VENUE_APPROVE", row.room(), room.department());
            if (row.user().equals(user) || dept || venue) {
                boolean actionable =
                        !row.user().equals(user)
                                && row.deadline().isAfter(clock.instant())
                                && ((row.status().equals("DEPT_PENDING") && dept)
                                        || (row.status().equals("VENUE_PENDING") && venue));
                result.add(view(row, actionable, room));
            }
        }
        return result;
    }

    @Transactional
    public View decide(String actor, UUID id, Decision decision) {
        var rights = rules.snapshot(actor);
        if (!rights.has("DEPT_APPROVE") && !rights.has("VENUE_APPROVE"))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "当前账号没有审批权限");
        boolean approve = decision != null && "APPROVE".equals(decision.decision());
        if (!approve && (decision == null || !"REJECT".equals(decision.decision())))
            throw bad("请选择通过或驳回");
        String reason = text(decision.reason(), !approve, "驳回须填写原因，审批说明最多 500 字");
        var room = rooms.lockRoom(row(id, false).room());
        Row row = row(id, true);
        if (actor.equals(row.user()))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "申请人须回避本人申请");
        boolean dept = rights.allows("DEPT_APPROVE", row.room(), row.dept());
        boolean venue = rights.allows("VENUE_APPROVE", row.room(), room.department());
        if (!dept && !venue) throw missing();
        if (!row.pending()) throw conflict("申请已结束，请刷新进度");
        boolean first = row.status().equals("DEPT_PENDING");
        if (!(first ? dept : venue))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "当前账号无权审批此环节");
        Instant now = clock.instant();
        if (!row.deadline().isAfter(now)) {
            expireLocked(row, now);
            return view(row(id, false), false, room);
        }
        String next, action, subject;
        if (!approve) {
            next = "REJECTED";
            action = "REJECTED";
            subject = "教室申请已驳回";
            rooms.release(row.room(), id);
        } else if (first) {
            next = "VENUE_PENDING";
            action = "DEPT_APPROVED";
            subject = "教室申请已通过院系初审";
        } else {
            // Room lock and occupancy insert belong to the same transaction as this state
            // transition.
            var applicant = accounts.requireAccount(row.user());
            if (!canApply(rules.snapshot(row.user()), applicant.department(), room))
                throw conflict("教室开放院系或申请权限已变更，申请人已无权使用该教室，可驳回本单");
            rooms.occupy(row.room(), id, row.start(), row.end());
            next = "APPROVED";
            action = "APPROVED";
            subject = "教室申请已批准";
        }
        update(row.id(), next, reason);
        event(row.id(), action, actor, now, reason);
        notify(row, next, subject, reason);
        return view(row(id, false), false, room);
    }

    List<UUID> overdue(Instant now) {
        return db.queryForList(
                """
SELECT id FROM room_application WHERE status IN ('DEPT_PENDING','VENUE_PENDING') AND deadline<=?
ORDER BY deadline,id LIMIT 100
""",
                UUID.class,
                Timestamp.from(now));
    }

    @Transactional
    public void expire(UUID id) {
        rooms.lockRoom(row(id, false).room());
        var row = row(id, true);
        Instant now = clock.instant();
        if (row.pending() && !row.deadline().isAfter(now)) expireLocked(row, now);
    }

    private void expireLocked(Row row, Instant now) {
        String reason = "审批期限已到，系统自动撤销";
        rooms.release(row.room(), row.id());
        update(row.id(), "EXPIRED", reason);
        event(row.id(), "EXPIRED", "system", now, reason);
        notify(row, "EXPIRED", "教室申请已自动撤销", reason);
    }

    private void notify(Row row, String status, String subject, String reason) {
        mail.enqueue(
                "room-app:" + row.id() + ":" + status,
                row.user(),
                subject,
                "申请 " + row.reference() + " · " + row.name() + "。" + reason);
    }

    private void update(UUID id, String status, String reason) {
        db.update("UPDATE room_application SET status=?,reason=? WHERE id=?", status, reason, id);
    }

    private void event(UUID id, String action, String actor, Instant now, String reason) {
        db.update(
                "INSERT INTO room_application_step(application_id,action,actor,occurred_at,reason)"
                        + " VALUES (?,?,?,?,?)",
                id,
                action,
                actor,
                Timestamp.from(now),
                reason);
        audit.record(actor, action, "ROOM_APPLICATION", id.toString(), reason);
    }

    private Row map(ResultSet r, int n) throws SQLException {
        return new Row(
                r.getObject("id", UUID.class),
                r.getString("reference"),
                r.getString("room_id"),
                r.getString("room_name"),
                r.getString("building"),
                r.getObject("floor", Integer.class),
                r.getString("room_number"),
                r.getString("applicant"),
                r.getString("department"),
                r.getTimestamp("starts_at").toInstant(),
                r.getTimestamp("ends_at").toInstant(),
                r.getString("purpose"),
                r.getString("status"),
                r.getTimestamp("deadline").toInstant(),
                r.getString("reason"));
    }

    private Row row(UUID id, boolean lock) {
        return db
                .query(
                        "SELECT * FROM room_application WHERE id=?" + (lock ? " FOR UPDATE" : ""),
                        this::map,
                        id)
                .stream()
                .findFirst()
                .orElseThrow(ApplicationWorkflow::missing);
    }

    private View view(Row r, boolean canReview, RoomOccupancy.RoomInfo currentRoom) {
        var steps =
                db.query(
                        "SELECT action,actor,occurred_at,reason FROM room_application_step WHERE"
                                + " application_id=? ORDER BY seq",
                        (s, n) ->
                                new Step(
                                        s.getString(1),
                                        s.getString(2),
                                        s.getTimestamp(3).toInstant(),
                                        s.getString(4)),
                        r.id());
        var start = r.start().atZone(ZONE);
        var end = r.end().atZone(ZONE);
        int endHour = end.toLocalDate().equals(start.toLocalDate()) ? end.getHour() : 24;
        // An application created before an address was recorded can still use the current directory.
        boolean useDirectory = r.building() == null && currentRoom != null;
        return new View(
                r.id(),
                r.reference(),
                r.room(),
                r.name(),
                useDirectory ? currentRoom.building() : r.building(),
                useDirectory ? currentRoom.floor() : r.floor(),
                useDirectory ? currentRoom.roomNumber() : r.roomNumber(),
                r.user(),
                r.dept(),
                start.toLocalDate(),
                start.getHour(),
                endHour,
                r.purpose(),
                r.status(),
                r.deadline(),
                r.reason(),
                canReview,
                steps);
    }

    private static String text(String input, boolean required, String message) {
        String value = input == null ? "" : input.strip();
        if ((required && value.isEmpty()) || value.length() > 500) throw bad(message);
        return value;
    }

    private static ResponseStatusException bad(String msg) {
        return new ResponseStatusException(HttpStatus.BAD_REQUEST, msg);
    }

    private static ResponseStatusException forbidden() {
        return new ResponseStatusException(HttpStatus.FORBIDDEN, "当前账号无权申请该教室");
    }

    private static ResponseStatusException missing() {
        return new ResponseStatusException(HttpStatus.NOT_FOUND, "找不到该申请");
    }

    private static ResponseStatusException conflict(String msg) {
        return new ResponseStatusException(HttpStatus.CONFLICT, msg);
    }
}
