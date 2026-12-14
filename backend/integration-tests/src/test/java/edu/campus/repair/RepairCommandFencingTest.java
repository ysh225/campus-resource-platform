package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.reset;
import static org.mockito.Mockito.verify;

import edu.campus.contract.ApprovalNotices;
import edu.campus.contract.SeatAllocations;
import edu.campus.transport.InternalServiceFailure;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

@SpringBootTest
@ActiveProfiles("test")
class RepairCommandFencingTest {
    @Autowired RepairOrders orders;
    @Autowired RepairCommands commands;
    @Autowired JdbcTemplate db;
    @MockitoSpyBean SeatAllocations seats;
    @MockitoSpyBean ApprovalNotices approvals;

    private final List<UUID> tickets = new ArrayList<>();
    private final List<String> rooms = new ArrayList<>();
    private final List<String> users = new ArrayList<>();
    private String room, reporter, dispatcher, tech;

    @BeforeEach
    void setup() {
        reset(seats, approvals);
        String suffix = UUID.randomUUID().toString().substring(0, 8);
        room = "fence-room-" + suffix;
        reporter = account("fence-reporter-" + suffix);
        dispatcher = account("fence-dispatcher-" + suffix);
        tech = account("fence-tech-" + suffix);
        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)",
                room, room);
        rooms.add(room);
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,'ROOM',?)",
                dispatcher, "物业调度", room);
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,'ROOM',?)",
                tech, "维修人员", room);
    }

    @AfterEach
    void cleanup() {
        reset(seats, approvals);
        for (UUID ticket : tickets) {
            db.update("DELETE FROM repair_command WHERE order_id=?", ticket);
            db.update("DELETE FROM repair_step WHERE order_id=?", ticket);
            db.update("DELETE FROM notification_outbox WHERE business_key LIKE ? OR business_key LIKE ?",
                    "repair:" + ticket + ":%", "M3:" + ticket + ":%");
            db.update("DELETE FROM seat_repair_block WHERE ticket_id=?", ticket);
            db.update("DELETE FROM seat_cancelled_source WHERE kind='REPAIR' AND source_id=?", ticket);
            db.update("DELETE FROM repair_order WHERE id=?", ticket);
        }
        for (String room : rooms) {
            db.update("DELETE FROM access_grant WHERE scope='ROOM' AND scope_value=?", room);
            db.update("DELETE FROM seat_room WHERE id=?", room);
        }
        for (String user : users) db.update("DELETE FROM identity_account WHERE username=?", user);
        tickets.clear();
        rooms.clear();
        users.clear();
    }

    @Test
    void staleFailureCannotOverwriteAReusedBudgetGeneration() {
        UUID ticket = assignedTicket();
        db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) "
                        + "VALUES (?,'START',?,now(),'PENDING')",
                ticket, tech);
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.START);
        Instant first = db.queryForObject("SELECT clock_timestamp()", Timestamp.class).toInstant();
        db.update("""
                UPDATE repair_command
                SET status='UNCERTAIN',attempt_count=1,first_attempt_at=?,last_attempt_at=?,
                    ever_uncertain=true,last_error_code=NULL,fencing_token=11
                WHERE order_id=? AND operation='START'
                """, Timestamp.from(first), Timestamp.from(first), ticket);

        // Same budget generation number as Gen-2 after a review reset, but this is Gen-1's late failure.
        var stale = new RepairCommands.DeliveryFailure(
                key,
                1,
                10,
                first,
                new InternalServiceFailure(HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "stale", false, null));
        commands.recordFailure(stale);

        var row = db.queryForMap("""
                SELECT status,last_error_code FROM repair_command
                WHERE order_id=? AND operation='START'
                """, ticket);
        assertThat(row.get("status")).isEqualTo("UNCERTAIN");
        assertThat(row.get("last_error_code")).isNull();
    }

    @Test
    void reviewDuringInFlightDeliveryInvalidatesLateSuccessAndFailure() throws Exception {
        UUID ticket = assignedTicket();
        db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) "
                        + "VALUES (?,'START',?,now(),'PENDING')",
                ticket, tech);
        String reference = db.queryForObject(
                "SELECT reference FROM repair_order WHERE id=?", String.class, ticket);
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.START);
        var entered = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        var calls = new AtomicInteger();
        doAnswer(invocation -> {
            if (calls.getAndIncrement() == 0) {
                entered.countDown();
                if (!release.await(5, TimeUnit.SECONDS)) throw new IllegalStateException("release timed out");
            }
            return invocation.callRealMethod();
        }).when(seats).startRepair(room, ticket, tech, reference);

        try (var pool = Executors.newSingleThreadExecutor()) {
            var first = pool.submit(() -> {
                commands.deliverSeat(key);
                return true;
            });
            assertThat(entered.await(5, TimeUnit.SECONDS)).isTrue();
            var firstRow = db.queryForMap("""
                    SELECT fencing_token,first_attempt_at,ever_uncertain
                    FROM repair_command WHERE order_id=? AND operation='START'
                    """, ticket);
            long firstToken = ((Number) firstRow.get("fencing_token")).longValue();
            Instant firstAttempt = ((Timestamp) firstRow.get("first_attempt_at")).toInstant();
            assertThat(firstRow.get("ever_uncertain")).isEqualTo(true);

            commands.recordFailure(new RepairCommands.DeliveryFailure(
                    key, 1, firstToken, firstAttempt,
                    new InternalServiceFailure(
                            HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "competing failure", false, null)));
            assertThat(commands.review(key)).isTrue();
            var afterReview = db.queryForMap("""
                    SELECT status,attempt_count,fencing_token,ever_uncertain
                    FROM repair_command WHERE order_id=? AND operation='START'
                    """, ticket);
            assertThat(afterReview.get("status")).isEqualTo("PENDING");
            assertThat(afterReview.get("attempt_count")).isEqualTo(0);
            assertThat(((Number) afterReview.get("fencing_token")).longValue()).isGreaterThan(firstToken);
            assertThat(afterReview.get("ever_uncertain")).isEqualTo(true);

            release.countDown();
            assertThatThrownBy(() -> first.get(10, TimeUnit.SECONDS))
                    .isInstanceOf(ExecutionException.class)
                    .hasCauseInstanceOf(RepairCommands.DeliveryFailure.class);
        }

        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, ticket))
                .isEqualTo("ASSIGNED");
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='START'",
                String.class, ticket)).isEqualTo("PENDING");
        assertThat(db.queryForObject("""
                SELECT count(*) FROM repair_step WHERE order_id=? AND action='STARTED'
                """, Integer.class, ticket)).isZero();

        long oldToken = 1;
        commands.recordFailure(new RepairCommands.DeliveryFailure(
                key, 1, oldToken, Instant.now(),
                new InternalServiceFailure(
                        HttpStatus.SERVICE_UNAVAILABLE, "M1_UNAVAILABLE", "late", true, null)));
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='START'",
                String.class, ticket)).isEqualTo("PENDING");

        reset(seats);
        commands.deliverSeat(key);
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, ticket))
                .isEqualTo("IN_PROGRESS");
        assertThat(db.queryForObject("""
                SELECT count(*) FROM repair_step WHERE order_id=? AND action='STARTED'
                """, Integer.class, ticket)).isOne();

        commands.recordFailure(new RepairCommands.DeliveryFailure(
                key, 999, oldToken, Instant.now(),
                new InternalServiceFailure(
                        HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "late", false, null)));
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='START'",
                String.class, ticket)).isEqualTo("SUCCEEDED");
    }

    @Test
    void expiredPersistedBudgetTransitionsWithoutCallingTheDependency() {
        UUID ticket = assignedTicket();
        db.update("""
                INSERT INTO repair_command(
                    order_id,operation,actor,requested_at,status,attempt_count,first_attempt_at,
                    last_attempt_at,ever_uncertain,fencing_token,retry_at)
                VALUES (?,'START',?,now(),'UNCERTAIN',2,clock_timestamp()-interval '16 minutes',
                    clock_timestamp()-interval '1 minute',true,5,clock_timestamp()+interval '1 hour')
                """, ticket, tech);
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.START);

        assertThat(commands.due()).contains(key);
        commands.deliverSeat(key);

        verify(seats, never()).startRepair(anyString(), any(), anyString(), anyString());
        var row = db.queryForMap("""
                SELECT status,last_error_code,review_since,retry_at
                FROM repair_command WHERE order_id=? AND operation='START'
                """, ticket);
        assertThat(row.get("status")).isEqualTo("NEEDS_REVIEW");
        assertThat(row.get("last_error_code")).isEqualTo("RETRY_EXHAUSTED");
        assertThat(row.get("review_since")).isNotNull();
        assertThat(commands.due()).doesNotContain(key);
    }

    @Test
    void twentyAttemptPersistedCountStopsBeforeCallingTheDependency() {
        UUID ticket = assignedTicket();
        db.update("""
                INSERT INTO repair_command(
                    order_id,operation,actor,requested_at,status,attempt_count,first_attempt_at,
                    last_attempt_at,ever_uncertain,fencing_token,retry_at)
                VALUES (?,'START',?,now(),'PENDING',20,clock_timestamp(),
                    clock_timestamp(),true,20,clock_timestamp())
                """, ticket, tech);
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.START);

        assertThat(commands.due()).contains(key);
        commands.deliverSeat(key);

        verify(seats, never()).startRepair(anyString(), any(), anyString(), anyString());
        assertThat(db.queryForObject("""
                SELECT status || ':' || last_error_code FROM repair_command
                WHERE order_id=? AND operation='START'
                """, String.class, ticket)).isEqualTo("NEEDS_REVIEW:RETRY_EXHAUSTED");
    }

    @Test
    void retryAfterBeyondTheBudgetStopsImmediatelyAtTheCountedLimit() {
        UUID ticket = assignedTicket();
        String reference = db.queryForObject(
                "SELECT reference FROM repair_order WHERE id=?", String.class, ticket);
        doThrow(new InternalServiceFailure(
                HttpStatus.TOO_MANY_REQUESTS,
                "M1_RATE_LIMIT",
                "busy",
                false,
                Duration.ofHours(24)))
                .when(seats).startRepair(room, ticket, tech, reference);

        assertThatThrownBy(() -> orders.start(tech, ticket))
                .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                    assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                    assertThat(failure.command().errorCode()).isEqualTo("RETRY_EXHAUSTED");
                    assertThat(failure.command().nextRetryAt()).isNull();
                });
        var row = db.queryForMap("""
                SELECT status,attempt_count,last_error_code,retry_at
                FROM repair_command WHERE order_id=? AND operation='START'
                """, ticket);
        assertThat(row.get("status")).isEqualTo("NEEDS_REVIEW");
        assertThat(row.get("attempt_count")).isEqualTo(1);
        assertThat(row.get("last_error_code")).isEqualTo("RETRY_EXHAUSTED");
        assertThat(((Timestamp) row.get("retry_at")).toInstant())
                .isAfter(Instant.parse("9000-01-01T00:00:00Z"));
    }

    @Test
    void sixConcurrentDeliveriesDoNotExhaustTheFiveConnectionPool() throws Exception {
        List<UUID> batch = new ArrayList<>();
        for (int i = 0; i < 6; i++) {
            UUID ticket = assignedTicket();
            batch.add(ticket);
            db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) "
                            + "VALUES (?,'START',?,now(),'PENDING')",
                    ticket, tech);
        }
        doAnswer(invocation -> {
            Thread.sleep(120);
            return invocation.callRealMethod();
        }).when(seats).startRepair(anyString(), any(UUID.class), anyString(), anyString());

        var ready = new CountDownLatch(batch.size());
        var go = new CountDownLatch(1);
        try (var pool = Executors.newFixedThreadPool(batch.size())) {
            var futures = batch.stream().map(ticket -> pool.submit(() -> {
                ready.countDown();
                if (!go.await(5, TimeUnit.SECONDS)) throw new IllegalStateException("start timed out");
                commands.deliverSeat(new RepairCommands.Key(ticket, RepairCommands.Operation.START));
                return true;
            })).toList();
            assertThat(ready.await(5, TimeUnit.SECONDS)).isTrue();
            go.countDown();
            for (var future : futures) {
                assertThat(future.get(20, TimeUnit.SECONDS)).isTrue();
            }
        }
        for (UUID ticket : batch) {
            assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, ticket))
                    .isEqualTo("IN_PROGRESS");
        }
    }

    @Test
    void expiredLeaseWithInFlightAttemptFencesOldCompletionForStartAcceptAndNotify() throws Exception {
        // 1. START: old attempt #1 is in flight when 30s lease expires; attempt #2 claims token+1 and succeeds.
        UUID startTicket = assignedTicket();
        String startRef = db.queryForObject("SELECT reference FROM repair_order WHERE id=?", String.class, startTicket);
        db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) VALUES (?,'START',?,now(),'PENDING')",
                startTicket, tech);
        var startKey = new RepairCommands.Key(startTicket, RepairCommands.Operation.START);
        var startEntered = new CountDownLatch(1);
        var startRelease = new CountDownLatch(1);
        var startCalls = new AtomicInteger();
        doAnswer(invocation -> {
            if (startCalls.getAndIncrement() == 0) {
                startEntered.countDown();
                if (!startRelease.await(5, TimeUnit.SECONDS)) throw new IllegalStateException("timed out");
            }
            return invocation.callRealMethod();
        }).when(seats).startRepair(room, startTicket, tech, startRef);

        try (var pool = Executors.newSingleThreadExecutor()) {
            var oldAttempt = pool.submit(() -> {
                commands.deliverSeat(startKey);
                return true;
            });
            assertThat(startEntered.await(5, TimeUnit.SECONDS)).isTrue();
            // Simulate 30s lease expiry while attempt #1 is still in flight.
            db.update("UPDATE repair_command SET lease_until = clock_timestamp() - interval '1 second' WHERE order_id=? AND operation='START'",
                    startTicket);
            // Attempt #2 claims a newer fencing_token and completes idempotently.
            commands.deliverSeat(startKey);
            assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, startTicket))
                    .isEqualTo("IN_PROGRESS");

            // Unblock old attempt #1: its late finalize/acknowledge MUST be fenced without duplicate STARTED steps.
            startRelease.countDown();
            assertThatThrownBy(() -> oldAttempt.get(10, TimeUnit.SECONDS))
                    .isInstanceOf(ExecutionException.class)
                    .hasCauseInstanceOf(RepairCommands.DeliveryFailure.class);
        }
        assertThat(db.queryForObject("SELECT count(*) FROM repair_step WHERE order_id=? AND action='STARTED'",
                Integer.class, startTicket)).isOne();
        assertThat(db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE ticket_id=?",
                Integer.class, startTicket)).isOne();
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='START'",
                String.class, startTicket)).isEqualTo("SUCCEEDED");

        // 2. ACCEPT: old attempt #1 is in flight when 30s lease expires; attempt #2 wins and old attempt is fenced.
        orders.complete(tech, startTicket, "fixed");
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at,rating,evaluation,status)
                VALUES (?,'ACCEPT',?,now(),5,'good','PENDING')
                """, startTicket, reporter);
        var acceptKey = new RepairCommands.Key(startTicket, RepairCommands.Operation.ACCEPT);
        var acceptEntered = new CountDownLatch(1);
        var acceptRelease = new CountDownLatch(1);
        var acceptCalls = new AtomicInteger();
        doAnswer(invocation -> {
            if (acceptCalls.getAndIncrement() == 0) {
                acceptEntered.countDown();
                if (!acceptRelease.await(5, TimeUnit.SECONDS)) throw new IllegalStateException("timed out");
            }
            return invocation.callRealMethod();
        }).when(seats).releaseRepair(room, startTicket, reporter);

        try (var pool = Executors.newSingleThreadExecutor()) {
            var oldAccept = pool.submit(() -> {
                commands.deliverSeat(acceptKey);
                return true;
            });
            assertThat(acceptEntered.await(5, TimeUnit.SECONDS)).isTrue();
            db.update("UPDATE repair_command SET lease_until = clock_timestamp() - interval '1 second' WHERE order_id=? AND operation='ACCEPT'",
                    startTicket);
            commands.deliverSeat(acceptKey);
            assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, startTicket))
                    .isEqualTo("CLOSED");

            acceptRelease.countDown();
            assertThatThrownBy(() -> oldAccept.get(10, TimeUnit.SECONDS))
                    .isInstanceOf(ExecutionException.class)
                    .hasCauseInstanceOf(RepairCommands.DeliveryFailure.class);
        }
        assertThat(db.queryForObject("SELECT count(*) FROM repair_step WHERE order_id=? AND action='ACCEPTED'",
                Integer.class, startTicket)).isOne();
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='ACCEPT'",
                String.class, startTicket)).isEqualTo("SUCCEEDED");

        // 3. NOTIFY: old attempt #1 is in flight when 30s lease expires; attempt #2 wins and old ack is fenced.
        UUID appId = UUID.randomUUID();
        db.update(con -> {
            var ps = con.prepareStatement("""
                    INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids,status)
                    VALUES (?,'NOTIFY',?,now(),?,'PENDING')
                    """);
            ps.setObject(1, startTicket);
            ps.setString(2, tech);
            ps.setArray(3, con.createArrayOf("uuid", new UUID[] {appId}));
            return ps;
        });
        var notifyKey = new RepairCommands.Key(startTicket, RepairCommands.Operation.NOTIFY);
        var notifyEntered = new CountDownLatch(1);
        var notifyRelease = new CountDownLatch(1);
        var notifyCalls = new AtomicInteger();
        doAnswer(invocation -> {
            if (notifyCalls.getAndIncrement() == 0) {
                notifyEntered.countDown();
                if (!notifyRelease.await(5, TimeUnit.SECONDS)) throw new IllegalStateException("timed out");
            }
            return null;
        }).when(approvals).notifyAffected(anyString(), any(UUID.class), anyString(), any(), any());

        try (var pool = Executors.newSingleThreadExecutor()) {
            var oldNotify = pool.submit(() -> {
                commands.deliverNotice(notifyKey);
                return true;
            });
            assertThat(notifyEntered.await(5, TimeUnit.SECONDS)).isTrue();
            db.update("UPDATE repair_command SET lease_until = clock_timestamp() - interval '1 second' WHERE order_id=? AND operation='NOTIFY'",
                    startTicket);
            commands.deliverNotice(notifyKey);
            assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='NOTIFY'",
                    String.class, startTicket)).isEqualTo("SUCCEEDED");

            notifyRelease.countDown();
            assertThatThrownBy(() -> oldNotify.get(10, TimeUnit.SECONDS))
                    .isInstanceOf(ExecutionException.class)
                    .hasCauseInstanceOf(RepairCommands.DeliveryFailure.class);
        }
        assertThat(db.queryForObject("SELECT status FROM repair_command WHERE order_id=? AND operation='NOTIFY'",
                String.class, startTicket)).isEqualTo("SUCCEEDED");
    }

    private UUID assignedTicket() {
        UUID ticket = orders.report(reporter, room, "fencing reproduction").id();
        tickets.add(ticket);
        orders.assign(dispatcher, ticket, tech);
        return ticket;
    }

    private String account(String username) {
        db.update("INSERT INTO identity_account VALUES (?,?,?,'STAFF','disabled')", username, username, "CS");
        users.add(username);
        return username;
    }
}
