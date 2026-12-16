package edu.campus.repair;

import edu.campus.contract.ApprovalNotices;
import edu.campus.contract.RoomDirectory;
import edu.campus.contract.SeatAllocations;
import edu.campus.transport.InternalApiFailure;
import edu.campus.transport.InternalServiceFailure;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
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
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.server.ResponseStatusException;

/** Durable commands to the seat and approval services. The order row serializes decisions. */
@Service
public class RepairCommands {
    enum Operation { START, ACCEPT, NOTIFY }
    record Key(UUID ticket, Operation operation) {}
    record CommandIntent(String actor, Integer rating, String evaluation, RepairCommandStatus status,
                         long fencingToken, boolean done) {}
    record CommandView(Operation operation, RepairCommandStatus status, String errorCode,
                       Instant lastAttemptAt, Instant nextRetryAt, boolean retryable,
                       boolean needsReview, boolean canRetry) {
        CommandView withCanRetry(boolean value) {
            return new CommandView(
                    operation, status, errorCode, lastAttemptAt, nextRetryAt,
                    retryable, needsReview, value);
        }
    }
    private record Target(String room, String reference, String technician, String reporter) {}
    private record Attempt(int number, long fencingToken, Instant firstAttemptAt) {}
    static final class DeliveryFailure extends RuntimeException {
        private final Key key;
        private final Attempt attempt;

        DeliveryFailure(Key key, Attempt attempt, RuntimeException cause) {
            super(cause);
            this.key = key;
            this.attempt = attempt;
        }

        DeliveryFailure(
                Key key, int attemptNumber, long fencingToken, Instant firstAttemptAt, RuntimeException cause) {
            this(key, new Attempt(attemptNumber, fencingToken, firstAttemptAt), cause);
        }

        Key key() { return key; }
        Attempt attempt() { return attempt; }
        RuntimeException cause() { return (RuntimeException) getCause(); }
    }

    private static final Logger log = LoggerFactory.getLogger(RepairCommands.class);
    private final JdbcTemplate db;
    private final SeatAllocations seats;
    private final ApprovalNotices approvals;
    private final RoomDirectory rooms;
    private final RepairHistory history;
    private final Clock clock;
    private final Duration resolutionTime;
    private final TransactionTemplate transactions;
    private final int maxAttempts;
    private final Duration maxReviewWindow;
    private final Duration leaseDuration;
    private static final Duration RECOVERY_DELAY = Duration.ofSeconds(60);
    private static final Timestamp TERMINAL_RETRY_AT =
            Timestamp.from(Instant.parse("9999-12-31T23:59:59Z"));

    RepairCommands(
            JdbcTemplate db,
            SeatAllocations seats,
            ApprovalNotices approvals,
            RoomDirectory rooms,
            RepairHistory history,
            Clock clock,
            PlatformTransactionManager transactionManager,
            @Value("${CAMPUS_REPAIR_RESOLUTION_MINUTES:1440}") long minutes,
            @Value("${CAMPUS_REPAIR_COMMAND_MAX_ATTEMPTS:20}") int maxAttempts,
            @Value("${CAMPUS_REPAIR_COMMAND_REVIEW_WINDOW_SECONDS:900}") long reviewWindowSeconds) {
        if (maxAttempts < 1 || reviewWindowSeconds < 1) {
            throw new IllegalArgumentException("Repair command retry limits must be positive");
        }
        this.db = db;
        this.seats = seats;
        this.approvals = approvals;
        this.rooms = rooms;
        this.history = history;
        this.clock = clock;
        this.resolutionTime = Duration.ofMinutes(minutes);
        this.maxAttempts = maxAttempts;
        this.maxReviewWindow = Duration.ofSeconds(reviewWindowSeconds);
        this.transactions = new TransactionTemplate(transactionManager);
        this.leaseDuration = Duration.ofSeconds(30);
    }

    CommandIntent intent(Key key) {
        return db.query("""
                SELECT actor,rating,evaluation,status,fencing_token,completed_at IS NOT NULL AS done
                FROM repair_command WHERE order_id=? AND operation=?
                """, (r,n) -> new CommandIntent(
                        r.getString("actor"),
                        r.getObject("rating", Integer.class),
                        r.getString("evaluation"),
                        RepairCommandStatus.parse(r.getString("status")),
                        r.getLong("fencing_token"),
                        r.getBoolean("done")),
                key.ticket(), key.operation().name())
                .stream().findFirst().orElse(null);
    }

    CommandIntent requested(Key key, String actor, Integer rating, String note) {
        CommandIntent original = intent(key);
        if (original == null) return null;
        if (!original.actor().equals(actor) || !Objects.equals(original.rating(), rating)
                || !Objects.equals(original.evaluation(), note)) {
            throw new ResponseStatusException(HttpStatus.CONFLICT, "该工单已登记其他处理结果，请刷新");
        }
        return original;
    }

    void enqueue(Key key, String actor, Integer rating, String note) {
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at,rating,evaluation,status)
                VALUES (?,?,?,?,?,?,'PENDING')
                """, key.ticket(),key.operation().name(),actor,Timestamp.from(databaseNow()),rating,note);
    }

    String pending(UUID ticket) {
        return db.queryForList("""
                SELECT operation FROM repair_command
                WHERE order_id=? AND operation IN ('START','ACCEPT')
                  AND completed_at IS NULL
                  AND status IN ('PENDING','RETRYABLE','UNCERTAIN','NEEDS_REVIEW')
                ORDER BY requested_at DESC
                """, String.class, ticket).stream().findFirst().orElse(null);
    }

    CommandView commandView(UUID ticket) {
        return db.query("""
                SELECT operation,status,last_error_code,last_attempt_at,retry_at,completed_at
                FROM repair_command
                WHERE order_id=? AND operation IN ('START','ACCEPT')
                ORDER BY requested_at DESC
                """, (r,n) -> {
                    RepairCommandStatus status = r.getTimestamp("completed_at") == null
                            ? RepairCommandStatus.parse(r.getString("status"))
                            : RepairCommandStatus.SUCCEEDED;
                    boolean retryable = RepairCommandStatus.RETRY_STATES.contains(status);
                    return new CommandView(
                            Operation.valueOf(r.getString("operation")),
                            status,
                            r.getString("last_error_code"),
                            instant(r.getTimestamp("last_attempt_at")),
                            retryable ? instant(r.getTimestamp("retry_at")) : null,
                            retryable,
                            status == RepairCommandStatus.NEEDS_REVIEW,
                            false);
                }, ticket).stream().findFirst().orElse(null);
    }

    CommandView commandView(Key key) {
        return db.query("""
                SELECT operation,status,last_error_code,last_attempt_at,retry_at,completed_at
                FROM repair_command WHERE order_id=? AND operation=?
                """, (r,n) -> {
                    RepairCommandStatus status = r.getTimestamp("completed_at") == null
                            ? RepairCommandStatus.parse(r.getString("status"))
                            : RepairCommandStatus.SUCCEEDED;
                    boolean retryable = RepairCommandStatus.RETRY_STATES.contains(status);
                    return new CommandView(
                            Operation.valueOf(r.getString("operation")),
                            status,
                            r.getString("last_error_code"),
                            instant(r.getTimestamp("last_attempt_at")),
                            retryable ? instant(r.getTimestamp("retry_at")) : null,
                            retryable,
                            status == RepairCommandStatus.NEEDS_REVIEW,
                            false);
                }, key.ticket(), key.operation().name()).stream().findFirst().orElse(null);
    }

    List<Key> due() {
        Instant now = databaseNow();
        Instant exhaustedBefore = now.minus(maxReviewWindow);
        return db.query("""
                SELECT order_id,operation FROM repair_command
                WHERE completed_at IS NULL
                  AND status IN ('PENDING','RETRYABLE','UNCERTAIN')
                  AND (lease_until IS NULL OR lease_until<=now())
                  AND (
                      retry_at<=now()
                      OR attempt_count>=?
                      OR (first_attempt_at IS NOT NULL AND first_attempt_at<=?)
                  )
                ORDER BY retry_at,order_id LIMIT 50
                """, (r,n) -> new Key(
                        r.getObject("order_id", UUID.class),
                        Operation.valueOf(r.getString("operation"))),
                maxAttempts, Timestamp.from(exhaustedBefore));
    }

    void requeue(Key key) {
        db.update("""
                UPDATE repair_command
                SET status='PENDING',attempt_count=0,first_attempt_at=NULL,
                    fencing_token=fencing_token+1,lease_until=NULL,
                    review_since=NULL,last_error_code=NULL,last_http_status=NULL,retry_at=now()
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                  AND status IN ('REJECTED','NEEDS_REVIEW')
                """, key.ticket(), key.operation().name());
    }

    void retryRejectedAcceptance(Key key, String actor, Integer rating, String note) {
        // A definitive rejection has no side effect. Never replace an uncertain or in-flight decision.
        int changed = db.update("""
                UPDATE repair_command SET actor=?, rating=?, evaluation=?, requested_at=clock_timestamp()
                WHERE order_id=? AND operation='ACCEPT' AND status='REJECTED' AND completed_at IS NULL
                """, actor, rating, note, key.ticket());
        if (changed != 1) throw new ResponseStatusException(HttpStatus.CONFLICT, "验收结果已更新，请刷新");
        requeue(key);
    }

    boolean review(Key key) {
        return db.update("""
                UPDATE repair_command
                SET status='PENDING',attempt_count=0,first_attempt_at=NULL,
                    fencing_token=fencing_token+1,lease_until=NULL,
                    review_since=NULL,last_http_status=NULL,last_error_code=NULL,retry_at=?
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                  AND status='NEEDS_REVIEW'
                """, Timestamp.from(databaseNow()), key.ticket(), key.operation().name()) == 1;
    }

    private Attempt claimAttempt(Key key) {
        return transactions.execute(status -> {
            Instant now = databaseNow();
            Instant exhaustedBefore = now.minus(maxReviewWindow);
            int exhausted = db.update("""
                    UPDATE repair_command
                    SET status='NEEDS_REVIEW',lease_until=NULL,retry_at=?,
                        last_error_code='RETRY_EXHAUSTED',
                        review_since=COALESCE(review_since,?)
                    WHERE order_id=? AND operation=? AND completed_at IS NULL
                      AND status IN ('PENDING','RETRYABLE','UNCERTAIN')
                      AND (
                          attempt_count>=?
                          OR (first_attempt_at IS NOT NULL AND first_attempt_at<=?)
                      )
                    """, TERMINAL_RETRY_AT, Timestamp.from(now),
                    key.ticket(), key.operation().name(), maxAttempts, Timestamp.from(exhaustedBefore));
            if (exhausted == 1) return null;
            Attempt attempt = db.query("""
                    UPDATE repair_command
                    SET status='UNCERTAIN',
                        attempt_count=attempt_count+1,
                        fencing_token=fencing_token+1,
                        first_attempt_at=COALESCE(first_attempt_at,?),
                        last_attempt_at=?,
                        ever_uncertain=true,
                        review_since=NULL,
                        retry_at=?,
                        lease_until=?
                    WHERE order_id=? AND operation=? AND completed_at IS NULL
                      AND status IN ('PENDING','RETRYABLE','UNCERTAIN')
                      AND (lease_until IS NULL OR lease_until<=?)
                    RETURNING attempt_count,fencing_token,first_attempt_at
                    """, (r,n) -> new Attempt(
                            r.getInt("attempt_count"),
                            r.getLong("fencing_token"),
                            instant(r.getTimestamp("first_attempt_at"))),
                    Timestamp.from(now), Timestamp.from(now),
                    Timestamp.from(now.plus(RECOVERY_DELAY)),
                    Timestamp.from(now.plus(leaseDuration)),
                    key.ticket(), key.operation().name(), Timestamp.from(now))
                    .stream().findFirst()
                    .orElse(null);
            return attempt;
        });
    }

    public void deliverSeat(Key key) {
        CommandIntent command = intent(key);
        if (command == null || command.done()) return;
        if (!RepairCommandStatus.RETRY_STATES.contains(command.status())) {
            return;
        }
        Attempt attempt = claimAttempt(key);
        if (attempt == null) return;
        Target target = db.queryForObject("""
                SELECT room_id,reference,technician,reporter FROM repair_order WHERE id=?
                """, (r,n) -> new Target(r.getString(1), r.getString(2), r.getString(3), r.getString(4)),key.ticket());
        try {
            UUID ticket = key.ticket();
            String actor = command.actor();
            if (key.operation() == Operation.START) {
                // The seat owner returns exactly the holds that existed at the first block, also on replay.
                List<UUID> affected = seats.startRepair(target.room(),ticket,actor,target.reference());
                requireStartEffect(target.room(),ticket);
                finalizeStart(key, attempt, command, affected);
            } else if (key.operation() == Operation.ACCEPT) {
                seats.releaseRepair(target.room(),ticket,actor);
                requireAcceptEffect(target.room(),ticket);
                finalizeAccept(key, attempt, command);
            } else {
                throw new IllegalArgumentException("Expected a seat command");
            }
        } catch (RuntimeException failure) {
            throw new DeliveryFailure(key, attempt, failure);
        }
    }

    private void finalizeStart(Key key, Attempt attempt, CommandIntent command, List<UUID> affected) {
        transactions.executeWithoutResult(status -> {
            Target target = lockTarget(key.ticket());
            requireCurrentAttempt(key, attempt);
            UUID ticket = key.ticket();
            String actor = command.actor();
            Instant now = clock.instant();
            db.update("UPDATE repair_order SET status='IN_PROGRESS',cycle=cycle+1,deadline=? WHERE id=?",
                    Timestamp.from(now.plus(resolutionTime)),ticket);
            history.record(ticket,"STARTED",actor,now,"开始维修");
            if (!affected.isEmpty()) {
                db.update(con -> {
                    var ps = con.prepareStatement("""
                            INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids,status)
                            VALUES (?,'NOTIFY',?,?,?,'PENDING')
                            """);
                    ps.setObject(1,ticket);
                    ps.setString(2,actor);
                    ps.setTimestamp(3,Timestamp.from(now));
                    ps.setArray(4,con.createArrayOf("uuid",affected.toArray(UUID[]::new)));
                    return ps;
                });
            }
            acknowledge(key, attempt.fencingToken());
        });
    }

    private void finalizeAccept(Key key, Attempt attempt, CommandIntent command) {
        transactions.executeWithoutResult(status -> {
            Target target = lockTarget(key.ticket());
            requireCurrentAttempt(key, attempt);
            UUID ticket = key.ticket();
            String actor = command.actor();
            boolean dispatch = command.rating() == null;
            db.update("""
                    UPDATE repair_order SET status='CLOSED',deadline=NULL,rating=?,evaluation=?,dispatcher_note=?
                    WHERE id=?
                    """, command.rating(), dispatch ? null : command.evaluation(),
                    dispatch ? command.evaluation() : null, ticket);
            String detail = dispatch ? command.evaluation() : command.rating() + " 分" +
                    (command.evaluation().isEmpty() ? "" : " · " + command.evaluation());
            long step = history.record(ticket, dispatch ? "DISPATCH_ACCEPTED" : "ACCEPTED", actor, clock.instant(), detail);
            history.notify(ticket, target.reference(), "step:" + step, List.of(target.technician()),
                    dispatch ? "调度员已通过验收" : "报修人已通过验收", detail);
            if (dispatch) history.notify(ticket, target.reference(), "step:" + step, List.of(target.reporter()),
                    "调度员已通过验收，可补充评价", detail);
            acknowledge(key, attempt.fencingToken());
        });
    }

    private Target lockTarget(UUID ticket) {
        return db.queryForObject("""
                SELECT room_id,reference,technician,reporter FROM repair_order WHERE id=? FOR UPDATE
                """, (r,n) -> new Target(r.getString(1), r.getString(2), r.getString(3), r.getString(4)),ticket);
    }

    private void requireCurrentAttempt(Key key, Attempt attempt) {
        Long token = db.query("""
                SELECT fencing_token FROM repair_command
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                  AND status='UNCERTAIN'
                FOR UPDATE
                """, (r,n) -> r.getLong("fencing_token"), key.ticket(), key.operation().name())
                .stream().findFirst().orElse(null);
        if (token == null || token != attempt.fencingToken()) {
            throw new IllegalStateException("Repair command attempt is no longer current");
        }
    }

    private record Affected(String room, String reference, List<UUID> applications) {
        static Affected read(ResultSet row, int index) throws SQLException {
            return new Affected(
                    row.getString("room_id"),
                    row.getString("reference"),
                    Arrays.stream((Object[]) row.getArray("application_ids").getArray())
                            .map(id -> UUID.fromString(id.toString())).toList());
        }
    }

    public void deliverNotice(Key key) {
        var affected = db.query("""
                SELECT t.room_id,t.reference,c.application_ids FROM repair_command c
                JOIN repair_order t ON t.id=c.order_id
                WHERE order_id=? AND operation='NOTIFY' AND completed_at IS NULL
                  AND c.status IN ('PENDING','RETRYABLE','UNCERTAIN')
                """, Affected::read,key.ticket()).stream().findFirst();
        if (affected.isEmpty()) return;
        CommandIntent command = intent(key);
        if (command == null || command.done()) return;
        Attempt attempt = claimAttempt(key);
        if (attempt == null) return;
        try {
            var data = affected.get();
            approvals.notifyAffected(
                    data.room(),
                    key.ticket(),
                    data.reference(),
                    rooms.room(data.room()).department(),
                    data.applications());
            transactions.executeWithoutResult(status -> acknowledge(key, attempt.fencingToken()));
        } catch (RuntimeException failure) {
            throw new DeliveryFailure(key, attempt, failure);
        }
    }

    CommandView recordFailure(RuntimeException thrown) {
        DeliveryFailure delivery = thrown instanceof DeliveryFailure failure
                ? failure
                : new DeliveryFailure(null, new Attempt(1, 0, clock.instant()), thrown);
        if (delivery.key() == null) return null;
        CommandIntent current = intent(delivery.key());
        if (current == null || current.done()) return commandView(delivery.key());
        if (current.fencingToken() != delivery.attempt().fencingToken()) {
            return commandView(delivery.key());
        }
        Instant now = databaseNow();
        Duration defaultDelay = RepairCommandPolicy.backoff(delivery.attempt().number());
        RepairCommandPolicy.FailureDecision decision = RepairCommandPolicy.classify(
                delivery.cause(),
                delivery.attempt().number(),
                delivery.attempt().firstAttemptAt(),
                now,
                maxAttempts,
                maxReviewWindow,
                defaultDelay);
        if (delivery.key().operation() != Operation.NOTIFY) {
            decision = inspectRepairReceipt(delivery.key(), decision);
        }
        int httpStatus = httpStatus(delivery.cause());
        Timestamp nextRetry = decision.status() == RepairCommandStatus.NEEDS_REVIEW ||
                decision.status() == RepairCommandStatus.REJECTED
                ? TERMINAL_RETRY_AT
                : Timestamp.from(now.plus(decision.retryDelay()));
        int updated = db.update("""
                UPDATE repair_command
                SET status=?,last_http_status=?,last_error_code=?,retry_at=?,lease_until=NULL,
                    review_since=CASE WHEN ?='NEEDS_REVIEW' THEN COALESCE(review_since,?) ELSE NULL END
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                  AND fencing_token=?
                """,
                decision.status().name(),
                httpStatus == 0 ? null : httpStatus,
                decision.code(),
                nextRetry,
                decision.status().name(),
                Timestamp.from(now),
                delivery.key().ticket(),
                delivery.key().operation().name(),
                delivery.attempt().fencingToken());
        if (updated == 1) {
            log.warn("Repair command {} for {} is {} ({})",
                    delivery.key().operation(), delivery.key().ticket(), decision.status(), decision.code());
        }
        return commandView(delivery.key());
    }

    private static int httpStatus(Throwable failure) {
        if (failure instanceof InternalServiceFailure remote) {
            return remote.getStatusCode().value();
        }
        if (failure instanceof InternalApiFailure internal) {
            return internal.getStatusCode().value();
        }
        return 0;
    }

    private void requireStartEffect(String roomId, UUID ticket) {
        var receipt = seats.repairReceipt(roomId, ticket);
        if (receipt == null || !receipt.exists() || receipt.releasedAt() != null || receipt.fencingActive()
                || !roomId.equals(receipt.blockRoomId())) {
            throw new IllegalStateException("START receipt does not prove an active room block");
        }
    }

    private void requireAcceptEffect(String roomId, UUID ticket) {
        var receipt = seats.repairReceipt(roomId, ticket);
        if (receipt == null || !receipt.exists() || receipt.releasedAt() == null
                || !roomId.equals(receipt.blockRoomId())) {
            throw new IllegalStateException("ACCEPT receipt does not prove the room block was released");
        }
    }

    private RepairCommandPolicy.FailureDecision inspectRepairReceipt(
            Key key,
            RepairCommandPolicy.FailureDecision decision) {
        if (decision.status() == RepairCommandStatus.NEEDS_REVIEW) return decision;
        Target target = db.query("""
                SELECT room_id,reference,technician,reporter FROM repair_order WHERE id=?
                """, (r,n) -> new Target(r.getString(1),r.getString(2),r.getString(3),r.getString(4)),key.ticket())
                .stream().findFirst().orElse(null);
        if (target == null) return decision;
        try {
            var receipt = seats.repairReceipt(target.room(),key.ticket());
            if (receipt.blockRoomId() != null && !receipt.blockRoomId().equals(target.room())) {
                return new RepairCommandPolicy.FailureDecision(
                        RepairCommandStatus.NEEDS_REVIEW, "REPAIR_ROOM_MISMATCH", Duration.ZERO);
            }
            if (key.operation() == Operation.START &&
                    (receipt.fencingActive()
                            || (receipt.exists() && receipt.releasedAt() != null))) {
                return new RepairCommandPolicy.FailureDecision(
                        RepairCommandStatus.NEEDS_REVIEW, "REPAIR_ALREADY_FENCED", Duration.ZERO);
            }
            if (key.operation() == Operation.ACCEPT && !receipt.exists()) {
                return new RepairCommandPolicy.FailureDecision(
                        RepairCommandStatus.NEEDS_REVIEW, "REPAIR_BLOCK_MISSING", Duration.ZERO);
            }
        } catch (RuntimeException ignored) {
            // The receipt service shares the same outage. Keep the original safe classification.
        }
        return decision;
    }

    private void acknowledge(Key key, long fencingToken) {
        int updated = db.update("""
                UPDATE repair_command
                SET status='SUCCEEDED',completed_at=?,last_attempt_at=?,last_error_code=NULL,
                    last_http_status=NULL,review_since=NULL,lease_until=NULL
                WHERE order_id=? AND operation=? AND completed_at IS NULL
                  AND status='UNCERTAIN' AND fencing_token=?
                """, Timestamp.from(databaseNow()), Timestamp.from(databaseNow()),
                key.ticket(),key.operation().name(),fencingToken);
        if (updated != 1) throw new IllegalStateException("Repair command acknowledgement fenced");
    }

    private static Instant instant(Timestamp value) {
        return value == null ? null : value.toInstant();
    }

    private Instant databaseNow() {
        return db.queryForObject("SELECT clock_timestamp()", Timestamp.class).toInstant();
    }
}
