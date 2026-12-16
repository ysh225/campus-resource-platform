package edu.campus.repair;

import edu.campus.contract.RoomDirectory;
import edu.campus.contract.RoomDirectory.RoomInfo;
import edu.campus.repair.RepairCommands.Key;
import edu.campus.repair.RepairCommands.Operation;
import edu.campus.identity.AccessRules;
import edu.campus.identity.IdentityAccounts;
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
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.server.ResponseStatusException;

@Service
public class RepairOrders {
    enum State { REPORTED, ASSIGNED, IN_PROGRESS, AWAITING_ACCEPTANCE, CLOSED }

    record Ticket(UUID id, String reference, String roomId, String roomName, String reporter, String technician,
                  String description, State status, Instant reportedAt, Instant deadline, int cycle,
                  Integer rating, String evaluation, String building, Integer floor, String roomNumber) {}

    record View(UUID id, String reference, String roomId, String roomName, String building, Integer floor, String roomNumber,
                String reporter, String technician,
                String description, State status, Instant reportedAt, Instant deadline, Integer rating,
                String evaluation, List<RepairHistory.Step> steps, boolean canAssign, boolean canStart,
                boolean canComplete, boolean canAccept, boolean dispatchAcceptance,
                boolean canRate, boolean acceptanceOverdue, String pendingAction,
                RepairCommands.CommandView command, RepairCommands.CommandView notificationCommand) {}
    record Choice(String id, String name, String building, Integer floor, String roomNumber) {}
    private record Locked(RoomInfo room, Ticket ticket) {}

    private final JdbcTemplate db;
    private final Clock clock;
    private final IdentityAccounts accounts;
    private final AccessRules access;
    private final RoomDirectory rooms;
    private final RepairCommands commands;
    private final TransactionTemplate transactions;
    private final RepairHistory history;
    private final Duration responseTime, resolutionTime, acceptanceTime;

    RepairOrders(JdbcTemplate db, Clock clock, IdentityAccounts accounts, AccessRules access, RoomDirectory rooms,
                 RepairCommands commands, TransactionTemplate transactions, RepairHistory history,
                 @Value("${CAMPUS_REPAIR_RESPONSE_MINUTES:60}") long response,
                 @Value("${CAMPUS_REPAIR_RESOLUTION_MINUTES:1440}") long resolution,
                 @Value("${CAMPUS_REPAIR_ACCEPTANCE_MINUTES:1440}") long acceptance) {
        if (response < 1 || response > 525600 || resolution < 1 || resolution > 525600
                || acceptance < 1 || acceptance > 525600)
            throw new IllegalArgumentException("维修响应、处理与验收时限须为 1 至 525600 分钟");
        this.db = db;
        this.clock = clock;
        this.accounts = accounts;
        this.access = access;
        this.rooms = rooms;
        this.commands = commands;
        this.transactions = transactions;
        this.history = history;
        this.responseTime = Duration.ofMinutes(response);
        this.resolutionTime = Duration.ofMinutes(resolution);
        this.acceptanceTime = Duration.ofMinutes(acceptance);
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
        var room = rooms.room(roomId);
        if (!canReport(room, department)) throw forbidden("当前账号无法在此教室报修");
        UUID id = UUID.randomUUID();
        Instant now = clock.instant();
        db.update("""
                INSERT INTO repair_order(id,room_id,room_name,reporter,description,status,reported_at,deadline,building,floor,room_number)
                VALUES (?,?,?,?,?,'REPORTED',?,?,?,?,?)
                """, id, room.id(), room.name(), user, detail, ts(now), ts(now.plus(responseTime)),room.building(),room.floor(),room.roomNumber());
        Ticket t = read(id, false);
        long step = history.record(id, "REPORTED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), access.usersWith("REPAIR_DISPATCH", room.id(), room.department()),
                "新报修工单待派单", room.name() + " · " + detail);
        return view(user, room, t, access.snapshot(user));
    }

    @Transactional(readOnly=true, isolation=org.springframework.transaction.annotation.Isolation.REPEATABLE_READ)
    public List<View> list(String user) {
        var rights = access.snapshot(user);
        Map<String,RoomInfo> catalog;
        try {
            catalog = rooms.catalog().stream().collect(Collectors.toMap(RoomInfo::id, Function.identity()));
        } catch (ResponseStatusException outage) {
            if (!outage.getStatusCode().is5xxServerError()) throw outage;
            catalog = Map.of();
        }
        final Map<String,RoomInfo> locations = catalog;
        return db.query("""
                SELECT * FROM repair_order WHERE reporter=? OR technician=? OR ?
                ORDER BY reported_at DESC, id
                """, this::map, user, user, rights.has("REPAIR_DISPATCH")).stream()
                .filter(ticket -> visible(user, ticket, locations.getOrDefault(ticket.roomId,snapshot(ticket)), rights))
                .map(ticket -> view(user, locations.getOrDefault(ticket.roomId,snapshot(ticket)), ticket, rights)).toList();
    }

    List<String> technicians(String user, UUID id) {
        Ticket ticket = read(id, false);
        var room = roomFor(ticket);
        var rights = access.snapshot(user);
        if (!visible(user, ticket, room, rights)) throw missing();
        if (!rights.allows("REPAIR_DISPATCH", room.id(), room.department()))
            throw forbidden("当前账号无权在该教室派单");
        return access.usersWith("REPAIR_WORK", room.id(), room.department()).stream()
                .filter(name -> !name.equals(ticket.reporter)).toList();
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
        if (technician.equals(t.reporter)) throw bad("请选择报修人以外的维修人员");
        if (technician.equals(t.technician)) throw conflict("工单已指派给该维修人员");
        Instant now = clock.instant();
        markOverdue(t, room, now);
        State next = t.status == State.IN_PROGRESS ? State.IN_PROGRESS : State.ASSIGNED;
        db.update("UPDATE repair_order SET technician=?,status=? WHERE id=?", technician, next.name(), id);
        long step = history.record(id, "ASSIGNED", user, now, "指派给 " + technician);
        history.notify(id, t.reference(), stepKey(step), List.of(technician), "收到维修派单", room.name() + " · " + t.description);
        return refreshed(user, current);
    }

    public View start(String user, UUID id) {
        Key key = new Key(id,Operation.START);
        Locked current = transactions.execute(status -> {
            Locked locked = visibleTo(user,id);
            requireTechnician(user,locked);
            var command = commands.requested(key,user,null,null);
            if (command == null) {
                requireIdle(id);
                requireState(locked.ticket,State.ASSIGNED,"请从已派单的工单开始维修");
                markOverdue(locked.ticket,locked.room,clock.instant());
                commands.enqueue(key,user,null,null);
            } else if (command.status() == RepairCommandStatus.NEEDS_REVIEW) {
                throw new RepairCommandFailure(commands.commandView(key));
            } else if (command.status() == RepairCommandStatus.REJECTED) {
                requireState(locked.ticket,State.ASSIGNED,"请从已派单的工单开始维修");
                commands.requeue(key);
                history.record(id,"COMMAND_RETRIED",user,clock.instant(),key.operation().name());
            }
            return locked;
        });
        synchronize(key, user);
        return refreshed(user,current);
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
        db.update("UPDATE repair_order SET status='AWAITING_ACCEPTANCE',cycle=cycle+1,deadline=? WHERE id=?",
                ts(now.plus(acceptanceTime)), id);
        long step = history.record(id, "COMPLETED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step), List.of(t.reporter), "维修完工待验收", detail);
        return refreshed(user, current);
    }

    @Transactional
    public View returnForRepair(String user, UUID id, String note) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        boolean dispatch = dispatchAcceptance(user, current);
        requireState(t, State.AWAITING_ACCEPTANCE, "当前工单未处于待验收状态");
        String detail = text(note, true, "请填写退回原因（最多 500 字）");
        Instant now = clock.instant();
        markOverdue(t, current.room, now);
        db.update("UPDATE repair_order SET status='IN_PROGRESS',cycle=cycle+1,deadline=? WHERE id=?",
                ts(now.plus(resolutionTime)), id);
        long step = history.record(id, dispatch ? "DISPATCH_RETURNED" : "RETURNED", user, now, detail);
        history.notify(id, t.reference(), stepKey(step),
                dispatch ? List.of(t.technician, t.reporter) : List.of(t.technician), "工单已退回维修", detail);
        return refreshed(user, current);
    }

    public View accept(String user, UUID id, Integer rating, String note) {
        Key key = new Key(id,Operation.ACCEPT);
        Locked current = transactions.execute(status -> {
            Locked locked = visibleTo(user,id);
            boolean dispatch = dispatchAcceptance(user, locked);
            if (dispatch && rating != null) throw forbidden("维修评分由报修人填写");
            if (!dispatch) requireRating(rating);
            String evaluation = text(note, dispatch, dispatch ? "请填写验收说明（最多 500 字）" : "评价说明最多 500 字");
            var command = commands.intent(key);
            if (command == null || command.status() == RepairCommandStatus.REJECTED) {
                requireIdle(id);
                requireState(locked.ticket, State.AWAITING_ACCEPTANCE, "当前工单未处于待验收状态");
                markOverdue(locked.ticket, locked.room, clock.instant());
                if (command == null) {
                    commands.enqueue(key,user,rating,evaluation);
                } else {
                    commands.retryRejectedAcceptance(key, user, rating, evaluation);
                    history.record(id,"COMMAND_RETRIED",user,clock.instant(),key.operation().name());
                }
            } else {
                commands.requested(key,user,rating,evaluation);
                if (command.status() == RepairCommandStatus.NEEDS_REVIEW)
                    throw new RepairCommandFailure(commands.commandView(key));
            }
            return locked;
        });
        synchronize(key, user);
        return refreshed(user,current);
    }

    @Transactional
    public View rate(String user, UUID id, Integer rating, String note) {
        Locked current = forActor(user, id);
        Ticket t = current.ticket;
        if (!user.equals(t.reporter)) throw forbidden("仅报修人可以评价");
        requireState(t, State.CLOSED, "请在验收通过后评价");
        if (t.rating != null) throw conflict("该工单已评价");
        requireRating(rating);
        String evaluation = text(note, false, "评价说明最多 500 字");
        db.update("UPDATE repair_order SET rating=?,evaluation=? WHERE id=?", rating, evaluation, id);
        String detail = rating + " 分" + (evaluation.isEmpty() ? "" : " · " + evaluation);
        long step = history.record(id, "RATED", user, clock.instant(), detail);
        history.notify(id, t.reference(), stepKey(step), List.of(t.technician), "报修人已评价", detail);
        return refreshed(user, current);
    }

    private void synchronize(Key key, String user) {
        try {
            if (key.operation() == Operation.NOTIFY) commands.deliverNotice(key);
            else commands.deliverSeat(key);
        } catch (RuntimeException remote) {
            var command = commands.recordFailure(remote);
            if (command != null && command.status() == RepairCommandStatus.SUCCEEDED) {
                return;
            }
            if (command != null) throw new RepairCommandFailure(command);
            throw remote;
        }
    }

    public RepairCommands.CommandView review(String user, UUID id, Operation operation) {
        if (operation == null) throw bad("请选择需要重新核验的操作");
        Key key = new Key(id,operation);
        transactions.executeWithoutResult(status -> {
            Locked current = visibleTo(user,id);
            authorizeReview(user,current,operation);
            if (!commands.review(key)) throw conflict("该操作不处于需要重新核验的状态");
            history.record(id,"COMMAND_REVIEWED",user,clock.instant(),operation.name());
        });
        try {
            if (operation == Operation.NOTIFY) commands.deliverNotice(key);
            else commands.deliverSeat(key);
        } catch (RuntimeException remote) {
            commands.recordFailure(remote);
        }
        var command = commandViewForUser(user, id, operation);
        if (command == null) throw missing();
        return command;
    }

    private void authorizeReview(String user, Locked current, Operation operation) {
        var rights = access.snapshot(user);
        if (!hasReviewAuthority(user, current.ticket, current.room, rights, operation)) {
            switch (operation) {
                case START -> requireTechnician(user, current);
                case ACCEPT -> throw forbidden("当前账号无权重新核验验收结果");
                case NOTIFY -> access.require(user, "REPAIR_DISPATCH",
                        current.room.id(), current.room.department());
            }
        }
        if (!validReviewState(current.ticket, operation)) {
            switch (operation) {
                case START -> throw conflict("当前工单状态不允许重新核验开工结果");
                case ACCEPT -> throw conflict("当前工单不在待验收状态");
                case NOTIFY -> { }
            }
        }
    }

    private boolean canReview(
            String user, Ticket ticket, RoomInfo room, AccessRules.Snapshot rights, Operation operation) {
        return hasReviewAuthority(user, ticket, room, rights, operation)
                && validReviewState(ticket, operation);
    }

    private boolean hasReviewAuthority(
            String user, Ticket ticket, RoomInfo room, AccessRules.Snapshot rights, Operation operation) {
        return switch (operation) {
            case START -> user.equals(ticket.technician())
                    && rights.allows("REPAIR_WORK", room.id(), room.department());
            case ACCEPT -> {
                var intent = commands.intent(new Key(ticket.id, Operation.ACCEPT));
                boolean dispatch = !user.equals(ticket.technician)
                        && rights.allows("REPAIR_DISPATCH", room.id(), room.department());
                yield (user.equals(ticket.reporter) && (intent == null || user.equals(intent.actor())))
                        || (dispatch && intent != null && (user.equals(intent.actor()) || overdueAcceptance(ticket)));
            }
            case NOTIFY -> rights.allows("REPAIR_DISPATCH", room.id(), room.department());
        };
    }

    private static boolean validReviewState(Ticket ticket, Operation operation) {
        return switch (operation) {
            case START -> ticket.status() == State.ASSIGNED || ticket.status() == State.IN_PROGRESS;
            case ACCEPT -> ticket.status() == State.AWAITING_ACCEPTANCE;
            case NOTIFY -> true;
        };
    }

    private RepairCommands.CommandView commandViewForUser(String user, UUID id, Operation operation) {
        Ticket ticket = read(id, false);
        RoomInfo room = roomFor(ticket);
        var rights = access.snapshot(user);
        RepairCommands.CommandView command = commands.commandView(new Key(id, operation));
        if (command == null) return null;
        return command.withCanRetry(command.needsReview()
                && canReview(user, ticket, room, rights, operation));
    }

    private void requireTechnician(String user, Locked current) {
        if (!user.equals(current.ticket.technician)) throw forbidden("只有当前被派单的维修人员可以操作");
        access.require(user, "REPAIR_WORK", current.room.id(), current.room.department());
    }

    private boolean dispatchAcceptance(String user, Locked current) {
        if (user.equals(current.ticket.technician)) throw forbidden("维修人员无法验收自己维修的工单");
        if (user.equals(current.ticket.reporter)) return false;
        access.require(user, "REPAIR_DISPATCH", current.room.id(), current.room.department());
        return true;
    }

    private boolean overdueAcceptance(Ticket t) {
        return t.status == State.AWAITING_ACCEPTANCE && !clock.instant().isBefore(t.deadline);
    }

    private static void requireRating(Integer rating) {
        if (rating == null || rating < 1 || rating > 5) throw bad("请填写 1 至 5 分的维修评分");
    }

    private static void requireState(Ticket ticket, State state, String message) {
        if (ticket.status != state) throw conflict(message);
    }

    private static boolean assignable(State state) {
        return state == State.REPORTED || state == State.ASSIGNED || state == State.IN_PROGRESS;
    }

    private void requireIdle(UUID id) {
        if (commands.pending(id) != null) throw conflict("该工单正在同步座位状态，请稍后刷新");
    }

    private Locked forActor(String user, UUID id) {
        Locked current = visibleTo(user,id);
        requireIdle(id);
        return current;
    }

    private Locked visibleTo(String user, UUID id) {
        Locked current = locked(id);
        if (!visible(user, current.ticket, current.room, access.snapshot(user))) throw missing();
        return current;
    }

    private Locked locked(UUID id) {
        Ticket ticket = read(id,true);
        return new Locked(roomFor(ticket),ticket);
    }

    private RoomInfo roomFor(Ticket ticket) {
        try {
            return rooms.room(ticket.roomId);
        } catch (ResponseStatusException outage) {
            if (!outage.getStatusCode().is5xxServerError()) throw outage;
            return snapshot(ticket);
        }
    }

    private RoomInfo snapshot(Ticket ticket) {
        // A missing current department deliberately excludes department-scoped grants.
        return new RoomInfo(ticket.roomId,ticket.roomName,null,0,0,List.of(),false,
                ticket.building,ticket.floor,ticket.roomNumber);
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
        String pending = commands.pending(t.id);
        RepairCommands.CommandView command = commands.commandView(t.id);
        if (command != null) {
            command = command.withCanRetry(command.needsReview()
                    && canReview(user, t, room, rights, command.operation()));
        }
        RepairCommands.CommandView notification = null;
        if (dispatch) {
            notification = commands.commandView(new Key(t.id, Operation.NOTIFY));
            if (notification != null) {
                notification = notification.withCanRetry(notification.needsReview()
                        && canReview(user, t, room, rights, Operation.NOTIFY));
            }
        }
        boolean reporter = user.equals(t.reporter);
        boolean canAccept = pending == null && t.status == State.AWAITING_ACCEPTANCE
                && !user.equals(t.technician) && (reporter || dispatch);
        return new View(t.id, t.reference, t.roomId, t.roomName, room.building(), room.floor(), room.roomNumber(),
                t.reporter, t.technician, t.description, t.status, t.reportedAt,
                t.deadline, t.rating, t.evaluation, history.steps(t.id), pending == null && dispatch && assignable(t.status),
                pending == null && worker && t.status == State.ASSIGNED, pending == null && worker && t.status == State.IN_PROGRESS,
                canAccept, canAccept && !reporter, reporter && t.status == State.CLOSED && t.rating == null,
                overdueAcceptance(t), pending,
                command, notification);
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
                rs.getObject("rating", Integer.class), rs.getString("evaluation"),rs.getString("building"),
                rs.getObject("floor",Integer.class),rs.getString("room_number"));
    }

    List<UUID> due(Instant now) {
        return db.queryForList("""
                SELECT id FROM repair_order r WHERE deadline<=?
                AND NOT EXISTS (SELECT 1 FROM repair_command c WHERE c.order_id=r.id AND c.operation='START'
                                AND c.completed_at IS NULL AND c.status<>'REJECTED')
                AND NOT EXISTS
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
        if (!"START".equals(commands.pending(id))) markOverdue(current.ticket, current.room, clock.instant());
    }

    private void markOverdue(Ticket t, RoomInfo room, Instant now) {
        if (t.deadline == null || now.isBefore(t.deadline)) return;
        String phase = switch (t.status) {
            case IN_PROGRESS -> "RESOLUTION";
            case AWAITING_ACCEPTANCE -> "ACCEPTANCE";
            default -> "RESPONSE";
        };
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
        return switch (phase) {
            case "ACCEPTANCE" -> "验收已超时，请调度员核实维修结果并处理";
            case "RESOLUTION" -> "已到处理时限，本轮维修尚未完工";
            default -> "已到响应时限，维修人员尚未开工";
        };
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
