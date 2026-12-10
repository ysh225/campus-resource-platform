package edu.campus.repair;

import edu.campus.contract.ApprovalNotices;
import edu.campus.contract.RoomDirectory;
import edu.campus.contract.SeatAllocations;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

/** Durable commands to the seat and approval services. The order row serializes decisions. */
@Service
public class RepairCommands {
    enum Operation { START, ACCEPT, NOTIFY }
    record Key(UUID ticket, Operation operation) {}
    record Intent(String actor, Integer rating, String evaluation, boolean done) {}
    private record Target(String room, String reference, String technician) {}

    private static final Logger log = LoggerFactory.getLogger(RepairCommands.class);
    private final JdbcTemplate db;
    private final SeatAllocations seats;
    private final ApprovalNotices approvals;
    private final RoomDirectory rooms;
    private final RepairHistory history;
    private final Clock clock;
    private final Duration resolutionTime;

    RepairCommands(JdbcTemplate db, SeatAllocations seats, ApprovalNotices approvals, RoomDirectory rooms,
                   RepairHistory history, Clock clock, @Value("${CAMPUS_REPAIR_RESOLUTION_MINUTES:1440}") long minutes) {
        this.db = db;
        this.seats = seats;
        this.approvals = approvals;
        this.rooms = rooms;
        this.history = history;
        this.clock = clock;
        this.resolutionTime = Duration.ofMinutes(minutes);
    }

    private Intent intent(Key key) {
        return db.query("""
                SELECT actor,rating,evaluation,completed_at IS NOT NULL AS done
                FROM repair_command WHERE order_id=? AND operation=?
                """, (r,n) -> new Intent(r.getString("actor"),r.getObject("rating",Integer.class),
                        r.getString("evaluation"),r.getBoolean("done")), key.ticket(),key.operation().name())
                .stream().findFirst().orElse(null);
    }

    boolean requested(Key key, String actor, Integer rating, String note) {
        Intent original = intent(key);
        if (original == null) return false;
        if (!original.actor().equals(actor) || !Objects.equals(original.rating(), rating)
                || !Objects.equals(original.evaluation(), note))
            throw new ResponseStatusException(HttpStatus.CONFLICT, "该工单已登记其他处理结果，请刷新");
        return true;
    }

    void enqueue(Key key, String actor, Integer rating, String note) {
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at,rating,evaluation)
                VALUES (?,?,?,?,?,?)
                """, key.ticket(),key.operation().name(),actor,Timestamp.from(clock.instant()),rating,note);
    }

    String pending(UUID ticket) {
        return db.queryForList("""
                SELECT operation FROM repair_command WHERE order_id=? AND operation IN ('START','ACCEPT')
                AND completed_at IS NULL
                """, String.class, ticket).stream().findFirst().orElse(null);
    }

    List<Key> due() {
        return db.query("""
                SELECT order_id,operation FROM repair_command WHERE completed_at IS NULL AND retry_at<=now()
                ORDER BY retry_at,order_id LIMIT 50
                """, (r,n) -> new Key(r.getObject("order_id",UUID.class),Operation.valueOf(r.getString("operation"))));
    }

    void defer(Key key, RuntimeException failure) {
        db.update("""
                UPDATE repair_command SET retry_at=now()+interval '15 seconds'
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                """,key.ticket(),key.operation().name());
        log.warn("Repair command {} for {} awaits retry ({})", key.operation(),key.ticket(),
                failure.getClass().getSimpleName());
    }

    @Transactional
    public void deliverSeat(Key key) {
        Target target = db.queryForObject("""
                SELECT room_id,reference,technician FROM repair_order WHERE id=? FOR UPDATE
                """, (r,n) -> new Target(r.getString(1),r.getString(2),r.getString(3)),key.ticket());
        Intent command = intent(key);
        if (command.done()) return;
        UUID ticket = key.ticket();
        String actor = command.actor();
        if (key.operation() == Operation.START) {
            // The seat owner returns exactly the holds that existed at the first block, also on replay.
            List<UUID> affected = seats.startRepair(target.room(),ticket,actor,target.reference());
            var now = clock.instant();
            db.update("UPDATE repair_order SET status='IN_PROGRESS',cycle=cycle+1,deadline=? WHERE id=?",
                    Timestamp.from(now.plus(resolutionTime)),ticket);
            history.record(ticket,"STARTED",actor,now,"开始维修");
            if (!affected.isEmpty()) {
                db.update(con -> {
                    var ps = con.prepareStatement("""
                            INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids)
                            VALUES (?,'NOTIFY',?,?,?)
                            """);
                    ps.setObject(1,ticket);
                    ps.setString(2,actor);
                    ps.setTimestamp(3,Timestamp.from(now));
                    ps.setArray(4,con.createArrayOf("uuid",affected.toArray(UUID[]::new)));
                    return ps;
                });
            }
        } else if (key.operation() == Operation.ACCEPT) {
            seats.releaseRepair(target.room(),ticket,actor);
            db.update("UPDATE repair_order SET status='CLOSED',rating=?,evaluation=? WHERE id=?",
                    command.rating(),command.evaluation(),ticket);
            String detail = command.rating() + " 分" + (command.evaluation().isEmpty() ? "" : " · " + command.evaluation());
            long step = history.record(ticket,"ACCEPTED",actor,clock.instant(),detail);
            history.notify(ticket,target.reference(),"step:"+step,List.of(target.technician()),"报修人已通过验收",detail);
        } else {
            throw new IllegalArgumentException("Expected a seat command");
        }
        acknowledge(key);
    }

    private record Affected(String room, String reference, List<UUID> applications) {
        static Affected read(ResultSet row, int index) throws SQLException {
            return new Affected(row.getString("room_id"),row.getString("reference"),
                    Arrays.stream((Object[]) row.getArray("application_ids").getArray())
                            .map(id -> UUID.fromString(id.toString())).toList());
        }
    }

    // This delivery locks only its notice. Unavailable approval workers never hold up seat release.
    @Transactional
    public void deliverNotice(Key key) {
        var affected = db.query("""
                SELECT t.room_id,t.reference,c.application_ids FROM repair_command c
                JOIN repair_order t ON t.id=c.order_id
                WHERE order_id=? AND operation='NOTIFY' AND completed_at IS NULL FOR UPDATE OF c
                """, Affected::read,key.ticket()).stream().findFirst();
        if (affected.isEmpty()) return;
        var data = affected.get();
        approvals.notifyAffected(data.room(),key.ticket(),data.reference(),rooms.room(data.room()).department(),data.applications());
        acknowledge(key);
    }

    private void acknowledge(Key key) {
        db.update("UPDATE repair_command SET completed_at=? WHERE order_id=? AND operation=?",
                Timestamp.from(clock.instant()),key.ticket(),key.operation().name());
    }
}
