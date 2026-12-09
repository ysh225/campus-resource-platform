package edu.campus.repair;

import edu.campus.approval.ApprovalRepairNotices;
import edu.campus.identity.AccessRules;
import edu.campus.identity.IdentityAccounts;
import edu.campus.seat.RoomOccupancy;
import edu.campus.seat.RoomOccupancy.RoomInfo;
import edu.campus.seat.RoomRepairs;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.function.Function;
import java.util.stream.Collectors;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

@Service
public class RepairOrders {
    enum State { REPORTED, ASSIGNED, IN_PROGRESS, AWAITING_ACCEPTANCE, CLOSED }

    record Ticket(UUID id, String reference, String roomId, String roomName, String reporter, String technician,
                  String description, State status, Instant reportedAt, Instant deadline, int cycle,
                  Integer rating, String evaluation) {}

    record View(UUID id, String reference, String roomId, String roomName, String building, Integer floor, String roomNumber,
                String reporter, String technician,
                String description, State status, Instant reportedAt, Instant deadline, Integer rating,
                String evaluation, List<RepairHistory.Step> steps, boolean canAssign, boolean canStart,
                boolean canComplete, boolean canAccept) {}
    record Choice(String id, String name, String building, Integer floor, String roomNumber) {}
    private record Locked(RoomInfo room, Ticket ticket) {}

    private final JdbcTemplate db;
    private final Clock clock;
    private final IdentityAccounts accounts;
    private final AccessRules access;
    private final RoomOccupancy rooms;
    private final RoomRepairs occupancy;
    private final ApprovalRepairNotices approvals;
    private final RepairHistory history;
    private final Duration responseTime, resolutionTime;

    RepairOrders(JdbcTemplate db, Clock clock, IdentityAccounts accounts, AccessRules access, RoomOccupancy rooms,
                 RoomRepairs occupancy, ApprovalRepairNotices approvals, RepairHistory history,
                 @Value("${CAMPUS_REPAIR_RESPONSE_MINUTES:60}") long response,
                 @Value("${CAMPUS_REPAIR_RESOLUTION_MINUTES:1440}") long resolution) {
        if (response < 1 || response > 525600 || resolution < 1 || resolution > 525600)
            throw new IllegalArgumentException("维修响应与处理时限须为 1 至 525600 分钟");
        this.db = db;
        this.clock = clock;
        this.accounts = accounts;
        this.access = access;
        this.rooms = rooms;
        this.occupancy = occupancy;
        this.approvals = approvals;
        this.history = history;
        this.responseTime = Duration.ofMinutes(response);
        this.resolutionTime = Duration.ofMinutes(resolution);
    }

    List<Choice> choices(String user) {
        String department = accounts.requireAccount(user).department();
        return rooms.catalog().stream().filter(room -> canReport(room, department))
                .map(room -> new Choice(room.id(), room.name(), room.building(), room.floor(), room.roomNumber()))
                .toList();
    }

    private boolean canReport(RoomInfo room, String department) {
        return room.enabled() && (room.department() == null || room.department().equals(department));
    }

    @Transactional
    public View report(String user, String roomId, String description) {
        if (roomId == null || roomId.isBlank()) throw bad("请选择报修教室");
        String detail = text(description, true, "请填写故障描述（最多 500 字）");
        String department = accounts.requireAccount(user).department();
        var room = rooms.lockRoom(roomId);
        if (!canReport(room, department)) throw forbidden("当前账号无法在此教室报修");
        UUID id = UUID.randomUUID();
        Instant now = clock.instant();
        db.update("""
                INSERT INTO repair_order(id,room_id,room_name,reporter,description,status,reported_at,deadline)
                VALUES (?,?,?,?,?,'REPORTED',?,?)
                """, id, room.id(), room.name(), user, detail, ts(now), ts(now.plus(responseTime)));
        Ticket t = read(id, false);
        long step = history.record(id, "REPORTED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), access.usersWith("REPAIR_DISPATCH", room.id(), room.department()),
                "新报修工单待派单", room.name() + " · " + detail);
        return view(user, room, t, access.snapshot(user));
    }

    @Transactional(readOnly=true, isolation=org.springframework.transaction.annotation.Isolation.REPEATABLE_READ)
    public List<View> list(String user) {
        var rights = access.snapshot(user);
        Map<String, RoomInfo> catalog = rooms.catalog().stream()
                .collect(Collectors.toMap(RoomInfo::id, Function.identity()));
        return db.query("""
                SELECT * FROM repair_order WHERE reporter=? OR technician=? OR ?
                ORDER BY reported_at DESC, id
                """, this::map, user, user, rights.has("REPAIR_DISPATCH")).stream()
                .filter(ticket -> visible(user, ticket, catalog.get(ticket.roomId), rights))
                .map(ticket -> view(user, catalog.get(ticket.roomId), ticket, rights)).toList();
    }

    List<String> technicians(String user, UUID id) {
        Ticket ticket = read(id, false);
        var room = rooms.catalog().stream().filter(r -> r.id().equals(ticket.roomId)).findFirst().orElseThrow();
        var rights = access.snapshot(user);
        if (!visible(user, ticket, room, rights)) throw missing();
        if (!rights.allows("REPAIR_DISPATCH", room.id(), room.department()))
            throw forbidden("当前账号无权在该教室派单");
        return access.usersWith("REPAIR_WORK", room.id(), room.department());
    }

    @Transactional
    public View assign(String user, UUID id, String technician) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        RoomInfo room = current.room;
        access.require(user, "REPAIR_DISPATCH", room.id(), room.department());
        if (!assignable(t.status)) throw conflict("当前工单已结束维修派单，请刷新进度");
        if (technician == null || !access.allows(technician, "REPAIR_WORK", room.id(), room.department()))
            throw bad("请选择有该教室维修权限的人员");
        if (technician.equals(t.technician)) throw conflict("工单已指派给该维修人员");
        Instant now = clock.instant();
        markOverdue(t, room, now);
        State next = t.status == State.IN_PROGRESS ? State.IN_PROGRESS : State.ASSIGNED;
        db.update("UPDATE repair_order SET technician=?,status=? WHERE id=?", technician, next.name(), id);
        long step = history.record(id, "ASSIGNED", user, now, "指派给 " + technician);
        history.notify(id, t.reference(), stepKey(step), List.of(technician), "收到维修派单", room.name() + " · " + t.description);
        return refreshed(user, current);
    }

    @Transactional
    public View start(String user, UUID id) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        requireTechnician(user, current);
        requireState(t, State.ASSIGNED, "请从已派单的工单开始维修");
        Instant now = clock.instant();
        markOverdue(t, current.room, now);
        occupancy.start(t.roomId, t.id, user);
        approvals.notifyAffected(t.roomId, t.id);
        db.update("UPDATE repair_order SET status='IN_PROGRESS',cycle=cycle+1,deadline=? WHERE id=?",
                ts(now.plus(resolutionTime)), id);
        history.record(id, "STARTED", user, now, "开始维修");
        return refreshed(user, current);
    }

    @Transactional
    public View complete(String user, UUID id, String note) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        requireTechnician(user, current);
        requireState(t, State.IN_PROGRESS, "当前工单尚未进入维修或已经提交完工");
        String detail = text(note, true, "请填写完工说明（最多 500 字）");
        Instant now = clock.instant();
        markOverdue(t, current.room, now);
        db.update("UPDATE repair_order SET status='AWAITING_ACCEPTANCE',deadline=NULL WHERE id=?", id);
        long step = history.record(id, "COMPLETED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), List.of(t.reporter), "维修完工待验收", detail);
        return refreshed(user, current);
    }

    @Transactional
    public View returnForRepair(String user, UUID id, String note) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        requireAcceptance(user, t);
        String detail = text(note, true, "请填写退回原因（最多 500 字）");
        Instant now = clock.instant();
        db.update("UPDATE repair_order SET status='IN_PROGRESS',cycle=cycle+1,deadline=? WHERE id=?",
                ts(now.plus(resolutionTime)), id);
        long step = history.record(id, "RETURNED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), List.of(t.technician), "工单已退回维修", detail);
        return refreshed(user, current);
    }

    @Transactional
    public View accept(String user, UUID id, Integer rating, String note) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        requireAcceptance(user, t);
        if (rating == null || rating < 1 || rating > 5) throw bad("请填写 1 至 5 分的验收评分");
        String evaluation = text(note, false, "评价说明最多 500 字");
        Instant now = clock.instant();
        occupancy.release(t.roomId, t.id, user);
        db.update("UPDATE repair_order SET status='CLOSED',rating=?,evaluation=? WHERE id=?", rating, evaluation, id);
        String detail = rating + " 分" + (evaluation.isEmpty() ? "" : " · " + evaluation);
        long step = history.record(id, "ACCEPTED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), List.of(t.technician), "报修人已通过验收", detail);
        return refreshed(user, current);
    }

    private void requireTechnician(String user, Locked current) {
        if (!user.equals(current.ticket.technician)) throw forbidden("只有当前被派单的维修人员可以操作");
        access.require(user, "REPAIR_WORK", current.room.id(), current.room.department());
    }

    private void requireAcceptance(String user, Ticket t) {
        if (!user.equals(t.reporter)) throw forbidden("仅报修人可以验收该工单");
        requireState(t, State.AWAITING_ACCEPTANCE, "当前工单未处于待验收状态");
    }

    private static void requireState(Ticket ticket, State state, String message) {
        if (ticket.status != state) throw conflict(message);
    }

    private static boolean assignable(State state) {
        return state == State.REPORTED || state == State.ASSIGNED || state == State.IN_PROGRESS;
    }

    private Locked forActor(String user, UUID id) {
        Locked current = locked(id);
        if (!visible(user, current.ticket, current.room, access.snapshot(user))) throw missing();
        return current;
    }

    private Locked locked(UUID id) {
        String roomId = db.query("SELECT room_id FROM repair_order WHERE id=?", (r,n) -> r.getString(1), id)
                .stream().findFirst().orElseThrow(RepairOrders::missing);
        // Every participant acquires the room before the ticket, including the SLA scanner.
        RoomInfo room = rooms.lockRoom(roomId);
        return new Locked(room, read(id, true));
    }

    private boolean visible(String user, Ticket t, RoomInfo room, AccessRules.Snapshot rights) {
        return user.equals(t.reporter)
                || (user.equals(t.technician) && rights.allows("REPAIR_WORK", room.id(), room.department()))
                || rights.allows("REPAIR_DISPATCH", room.id(), room.department());
    }

    private View refreshed(String user, Locked current) {
        return view(user, current.room, read(current.ticket.id, false), access.snapshot(user));
    }

    private View view(String user, RoomInfo room, Ticket t, AccessRules.Snapshot rights) {
        boolean dispatch = rights.allows("REPAIR_DISPATCH", room.id(), room.department());
        boolean worker = user.equals(t.technician) && rights.allows("REPAIR_WORK", room.id(), room.department());
        return new View(t.id, t.reference, t.roomId, t.roomName, room.building(), room.floor(), room.roomNumber(),
                t.reporter, t.technician, t.description, t.status, t.reportedAt,
                t.deadline, t.rating, t.evaluation, history.steps(t.id), dispatch && assignable(t.status),
                worker && t.status == State.ASSIGNED, worker && t.status == State.IN_PROGRESS,
                user.equals(t.reporter) && t.status == State.AWAITING_ACCEPTANCE);
    }

    private Ticket read(UUID id, boolean lock) {
        return db.query("SELECT * FROM repair_order WHERE id=?" + (lock ? " FOR UPDATE" : ""), this::map, id)
                .stream().findFirst().orElseThrow(RepairOrders::missing);
    }

    private Ticket map(ResultSet rs, int index) throws SQLException {
        Timestamp deadline = rs.getTimestamp("deadline");
        return new Ticket(rs.getObject("id", UUID.class), rs.getString("reference"), rs.getString("room_id"), rs.getString("room_name"),
                rs.getString("reporter"), rs.getString("technician"), rs.getString("description"),
                State.valueOf(rs.getString("status")), rs.getTimestamp("reported_at").toInstant(),
                deadline == null ? null : deadline.toInstant(), rs.getInt("cycle"),
                rs.getObject("rating", Integer.class), rs.getString("evaluation"));
    }

    List<UUID> due(Instant now) {
        return db.queryForList("""
                SELECT id FROM repair_order r WHERE deadline<=? AND NOT EXISTS
                  (SELECT 1 FROM repair_escalation e WHERE e.order_id=r.id AND e.cycle=r.cycle)
                ORDER BY deadline,id LIMIT 100
                """, UUID.class, ts(now));
    }

    List<UUID> unrouted() {
        return db.queryForList("SELECT DISTINCT order_id FROM repair_escalation WHERE notified_at IS NULL",
                UUID.class);
    }

    @Transactional
    public void escalate(UUID id) {
        Locked current = locked(id);
        markOverdue(current.ticket, current.room, clock.instant());
    }

    private void markOverdue(Ticket t, RoomInfo room, Instant now) {
        if (t.deadline == null || now.isBefore(t.deadline)) return;
        String phase = t.status == State.IN_PROGRESS ? "RESOLUTION" : "RESPONSE";
        int inserted = db.update("""
                INSERT INTO repair_escalation(order_id,cycle,phase,deadline) VALUES (?,?,?,?)
                ON CONFLICT (order_id,cycle) DO NOTHING
                """, t.id, t.cycle, phase, ts(t.deadline));
        if (inserted == 1) {
            history.record(t.id, phase + "_ESCALATED", "system", now, overdueReason(phase));
            routeAlerts(t, room, now);
        }
    }

    @Transactional
    public void retryAlerts(UUID id) {
        Locked current = locked(id);
        routeAlerts(current.ticket, current.room, clock.instant());
    }

    private record Alert(int cycle, String phase) {}

    private void routeAlerts(Ticket ticket, RoomInfo room, Instant now) {
        UUID id = ticket.id();
        List<String> dispatchers = access.usersWith("REPAIR_DISPATCH", room.id(), room.department());
        if (dispatchers.isEmpty()) return; // Keep the audit and deliver once a dispatcher is granted this room.
        List<Alert> alerts = db.query("""
                SELECT cycle,phase FROM repair_escalation WHERE order_id=? AND notified_at IS NULL ORDER BY cycle
                """, (rs,n) -> new Alert(rs.getInt(1),rs.getString(2)), id);
        for (Alert alert : alerts) {
            history.notify(id, ticket.reference(), "escalation:" + alert.cycle, dispatchers, "维修工单超时升级",
                    room.name() + " · " + overdueReason(alert.phase));
            db.update("UPDATE repair_escalation SET notified_at=? WHERE order_id=? AND cycle=?",
                    ts(now), id, alert.cycle);
        }
    }

    private static String overdueReason(String phase) {
        return phase.equals("RESPONSE") ? "已到响应时限，维修人员尚未开工" : "已到处理时限，本轮维修尚未完工";
    }

    private static Timestamp ts(Instant instant) { return Timestamp.from(instant); }
    private static String stepKey(long sequence) { return "step:" + sequence; }

    private static String text(String input, boolean required, String message) {
        String value = input == null ? "" : input.strip();
        if ((required && value.isEmpty()) || value.length() > 500) throw bad(message);
        return value;
    }

    private static ResponseStatusException bad(String reason) {
        return new ResponseStatusException(HttpStatus.BAD_REQUEST, reason);
    }
    private static ResponseStatusException forbidden(String reason) {
        return new ResponseStatusException(HttpStatus.FORBIDDEN, reason);
    }
    private static ResponseStatusException conflict(String reason) {
        return new ResponseStatusException(HttpStatus.CONFLICT, reason);
    }
    private static ResponseStatusException missing() {
        return new ResponseStatusException(HttpStatus.NOT_FOUND, "找不到该工单");
    }
}
