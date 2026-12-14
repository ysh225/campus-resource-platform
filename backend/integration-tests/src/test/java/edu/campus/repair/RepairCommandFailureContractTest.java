package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.reset;

import com.sun.net.httpserver.HttpServer;
import edu.campus.contract.SeatAllocations;
import edu.campus.transport.InternalApiFailure;
import edu.campus.transport.InternalHttp;
import edu.campus.transport.InternalServiceFailure;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpStatus;
import org.springframework.http.HttpStatusCode;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.web.client.RestClientException;
import org.springframework.web.server.ResponseStatusException;

/**
 * WP-02c failure contract tests covering FC-04, FC-05, FC-07, and A-01/A-03/A-04/A-06 invariants
 * against real PostgreSQL transactions and loopback HTTP contracts.
 */
@SpringBootTest
@ActiveProfiles("test")
class RepairCommandFailureContractTest {
    @Autowired RepairOrders orders;
    @Autowired RepairCommands commands;
    @Autowired JdbcTemplate db;
    @MockitoSpyBean SeatAllocations seats;

    private final List<UUID> createdTickets = new ArrayList<>();
    private final List<String> createdRooms = new ArrayList<>();
    private final List<String> createdUsers = new ArrayList<>();
    private String room, otherRoom, reporter, dispatcher, tech, otherTech, outsider;

    @BeforeEach
    void setup() {
        reset(seats);
        String suffix = UUID.randomUUID().toString().substring(0, 8);
        room = "fc-room-" + suffix;
        otherRoom = "fc-other-" + suffix;
        reporter = createAccount("fc-rep-" + suffix, "CS");
        dispatcher = createAccount("fc-disp-" + suffix, "CS");
        tech = createAccount("fc-tech-" + suffix, "CS");
        otherTech = createAccount("fc-tech2-" + suffix, "CS");
        outsider = createAccount("fc-out-" + suffix, "ART");

        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)",
                room, room);
        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)",
                otherRoom, otherRoom);
        createdRooms.add(room);
        createdRooms.add(otherRoom);

        grant(dispatcher, "物业调度", room);
        grant(tech, "维修人员", room);
        grant(otherTech, "维修人员", room);
    }

    @AfterEach
    void teardown() {
        reset(seats);
        for (UUID ticket : createdTickets) {
            db.update("DELETE FROM notification_outbox WHERE business_key LIKE ? OR business_key LIKE ?",
                    "repair:" + ticket + ":%", "M3:" + ticket + ":%");
            db.update("DELETE FROM repair_command WHERE order_id=?", ticket);
            db.update("DELETE FROM repair_step WHERE order_id=?", ticket);
            db.update("DELETE FROM repair_escalation WHERE order_id=?", ticket);
            db.update("DELETE FROM seat_repair_affected_application WHERE ticket_id=?", ticket);
            db.update("DELETE FROM seat_repair_block WHERE ticket_id=?", ticket);
            db.update("DELETE FROM seat_cancelled_source WHERE kind='REPAIR' AND source_id=?", ticket);
            db.update("DELETE FROM repair_order WHERE id=?", ticket);
        }
        for (String r : createdRooms) {
            db.update("DELETE FROM access_grant WHERE scope='ROOM' AND scope_value=?", r);
            db.update("DELETE FROM seat_room WHERE id=?", r);
        }
        for (String u : createdUsers) {
            db.update("DELETE FROM access_grant WHERE username=?", u);
            db.update("DELETE FROM identity_account WHERE username=?", u);
        }
        createdTickets.clear();
        createdRooms.clear();
        createdUsers.clear();
    }

    private String createAccount(String user, String dept) {
        db.update("INSERT INTO identity_account VALUES (?,?,?,'STAFF','disabled')", user, user, dept);
        createdUsers.add(user);
        return user;
    }

    private void grant(String user, String role, String scopeRoom) {
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,'ROOM',?)",
                user, role, scopeRoom);
    }

    private UUID createAssignedTicket() {
        UUID id = orders.report(reporter, room, "WP-02c 故障契约测试报修").id();
        createdTickets.add(id);
        orders.assign(dispatcher, id, tech);
        return id;
    }

    private String referenceOf(UUID ticket) {
        return db.queryForObject("SELECT reference FROM repair_order WHERE id=?", String.class, ticket);
    }

    @Test
    void fc04PermanentAndConfigurationFourHundredsEnterNeedsReviewWithoutLeakageAndStopAutoRetry() {
        int[] statuses = {400, 401, 403, 404, 409, 418, 422};
        String[] codes = {
                "M1_INVALID_REQUEST",
                "DEPENDENCY_HTTP_401",
                "M1_FORBIDDEN",
                "M1_RESOURCE_NOT_FOUND",
                "M1_STATE_CONFLICT",
                "DEPENDENCY_HTTP_418",
                "M2_APPLICATION_MISSING"
        };
        for (int i = 0; i < statuses.length; i++) {
            UUID id = createAssignedTicket();
            String ref = referenceOf(id);
            String secretToken = "INTERNAL-SECRET-TOKEN-998877";
            doThrow(new InternalServiceFailure(
                    HttpStatusCode.valueOf(statuses[i]),
                    codes[i],
                    "internal error with " + secretToken + " http://127.0.0.1:8092",
                    false,
                    null))
                    .when(seats).startRepair(room, id, tech, ref);

            assertThatThrownBy(() -> orders.start(tech, id))
                    .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                        assertThat(failure.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
                        assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                        assertThat(failure.command().needsReview()).isTrue();
                        assertThat(failure.command().retryable()).isFalse();
                        assertThat(failure.getReason()).doesNotContain(secretToken, "127.0.0.1", "8092");
                    });

            var key = new RepairCommands.Key(id, RepairCommands.Operation.START);
            assertThat(commands.due()).doesNotContain(key);
            assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, id))
                    .isEqualTo("ASSIGNED");
            assertThat(db.queryForObject(
                    "SELECT status FROM repair_command WHERE order_id=? AND operation='START'",
                    String.class, id)).isEqualTo("NEEDS_REVIEW");
            assertThat(db.queryForObject(
                    "SELECT review_since IS NOT NULL FROM repair_command WHERE order_id=? AND operation='START'",
                    Boolean.class, id)).isTrue();
            // Conflicting actions stay blocked while START is in NEEDS_REVIEW.
            assertThatThrownBy(() -> orders.assign(dispatcher, id, otherTech))
                    .isInstanceOfSatisfying(ResponseStatusException.class,
                            ex -> assertThat(ex.getStatusCode()).isEqualTo(HttpStatus.CONFLICT));
        }
    }

    @Test
    void fc05TransportTimeoutMalformedAndFiveHundredsStayUncertainAndPreserveEverUncertainAcross4xx()
            throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/timeout", exchange -> {
            try {
                Thread.sleep(7_000);
            } catch (InterruptedException ignored) {
                Thread.currentThread().interrupt();
            }
            exchange.close();
        });
        server.createContext("/http502", exchange -> respond(exchange, 502, "{\"code\":\"M1_GATEWAY\"}", null));
        server.createContext("/http429-num", exchange -> respond(exchange, 429, "{\"code\":\"M1_RATE_LIMIT\"}", "9"));
        server.createContext("/http429-date", exchange -> respond(
                exchange, 429, "{\"code\":\"M1_RATE_LIMIT\"}", "Mon, 21 Oct 2030 07:28:00 GMT"));
        server.createContext("/http429-invalid", exchange -> respond(
                exchange, 429, "{\"code\":\"M1_RATE_LIMIT\"}", "not-a-delay"));
        server.createContext("/http429-large", exchange -> respond(
                exchange, 429, "{\"code\":\"M1_RATE_LIMIT\"}", "86401"));
        server.start();
        try {
            String baseUrl = "http://127.0.0.1:" + server.getAddress().getPort();
            var http = InternalHttp.client(baseUrl, "wp02c-test-token");

            // 1. Read timeout (>6s) -> TRANSPORT + outcomeUnknown=true -> UNCERTAIN
            assertThatThrownBy(() -> http.get().uri("/timeout").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class, ex -> {
                        assertThat(ex.stage()).isEqualTo(InternalServiceFailure.Stage.TRANSPORT);
                        assertThat(ex.outcomeUnknown()).isTrue();
                        assertThat(ex.code()).isEqualTo("DEPENDENCY_TRANSPORT_UNKNOWN");
                    });

            // 2. Connection refused -> TRANSPORT + outcomeUnknown=true
            HttpServer closed = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
            int unusedPort = closed.getAddress().getPort();
            closed.stop(0);
            var deadHttp = InternalHttp.client("http://127.0.0.1:" + unusedPort, "wp02c-test-token");
            assertThatThrownBy(() -> deadHttp.get().uri("/ping").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class, ex -> {
                        assertThat(ex.stage()).isEqualTo(InternalServiceFailure.Stage.TRANSPORT);
                        assertThat(ex.outcomeUnknown()).isTrue();
                    });

            // 3. 502 -> UNCERTAIN
            assertThatThrownBy(() -> http.get().uri("/http502").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class, ex -> {
                        assertThat(ex.getStatusCode().value()).isEqualTo(502);
                        assertThat(ex.outcomeUnknown()).isTrue();
                    });

            // 4. 429 numeric vs HTTP-date Retry-After
            assertThatThrownBy(() -> http.get().uri("/http429-num").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class, ex -> {
                        assertThat(ex.getStatusCode().value()).isEqualTo(429);
                        assertThat(ex.retryAfter()).isEqualTo(Duration.ofSeconds(9));
                    });
            assertThatThrownBy(() -> http.get().uri("/http429-date").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class, ex -> {
                        assertThat(ex.getStatusCode().value()).isEqualTo(429);
                        assertThat(ex.retryAfter()).isNotNull().isGreaterThan(Duration.ofMinutes(15));
                    });
            assertThatThrownBy(() -> http.get().uri("/http429-invalid").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class,
                            ex -> assertThat(ex.retryAfter()).isNull());
            assertThatThrownBy(() -> http.get().uri("/http429-large").retrieve().body(String.class))
                    .isInstanceOfSatisfying(InternalServiceFailure.class,
                            ex -> assertThat(ex.retryAfter()).isNotNull().isGreaterThan(Duration.ofDays(1)));

            // 5. Real DB: UNCERTAIN followed by 4xx keeps ever_uncertain=true and enters NEEDS_REVIEW (never REJECTED)
            UUID id = createAssignedTicket();
            String ref = referenceOf(id);
            doThrow(new RestClientException("malformed json"))
                    .doThrow(new InternalApiFailure(HttpStatus.CONFLICT, "M1_STATE_CONFLICT", "conflict"))
                    .when(seats).startRepair(room, id, tech, ref);

            assertThatThrownBy(() -> orders.start(tech, id))
                    .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                        assertThat(failure.getStatusCode()).isEqualTo(HttpStatus.SERVICE_UNAVAILABLE);
                        assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.UNCERTAIN);
                        assertThat(failure.command().errorCode()).isEqualTo("INVALID_DEPENDENCY_RESPONSE");
                        assertThat(failure.command().nextRetryAt()).isNotNull();
                    });
            assertThat(db.queryForObject(
                    "SELECT ever_uncertain FROM repair_command WHERE order_id=? AND operation='START'",
                    Boolean.class, id)).isTrue();

            assertThatThrownBy(() -> orders.start(tech, id))
                    .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                        assertThat(failure.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
                        assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                        assertThat(failure.command().errorCode()).isEqualTo("M1_STATE_CONFLICT");
                    });
            assertThat(db.queryForObject(
                    "SELECT ever_uncertain FROM repair_command WHERE order_id=? AND operation='START'",
                    Boolean.class, id)).isTrue();
        } finally {
            server.stop(0);
        }
    }

    @Test
    void fc07RequiresNewAttemptEvidenceSurvivesOuterTransactionRollbackAndPersistsRetryExhaustion() {
        UUID id = createAssignedTicket();
        String ref = referenceOf(id);

        // Simulate outer transaction failure AFTER beginAttempt(REQUIRES_NEW) commits and BEFORE recordFailure runs.
        doThrow(new RuntimeException("simulated post-attempt crash")).when(seats).startRepair(room, id, tech, ref);
        var key = new RepairCommands.Key(id, RepairCommands.Operation.START);
        orders.list(reporter); // smoke check
        db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) VALUES (?,'START',?,now(),'PENDING')",
                id, tech);

        assertThatThrownBy(() -> commands.deliverSeat(key))
                .isInstanceOf(RepairCommands.DeliveryFailure.class);

        // Even WITHOUT calling recordFailure (simulating process crash/rollback), REQUIRES_NEW persisted attempt evidence!
        var row = db.queryForMap("""
                SELECT status,attempt_count,first_attempt_at,last_attempt_at,ever_uncertain
                FROM repair_command WHERE order_id=? AND operation='START'
                """, id);
        assertThat(row.get("status")).isEqualTo("UNCERTAIN");
        assertThat(row.get("attempt_count")).isEqualTo(1);
        assertThat(row.get("first_attempt_at")).isNotNull();
        assertThat(row.get("last_attempt_at")).isNotNull();
        assertThat(row.get("ever_uncertain")).isEqualTo(true);

        // Simulate 15-minute budget elapsed on persisted first_attempt_at (surviving restart).
        db.update("""
                UPDATE repair_command SET first_attempt_at = clock_timestamp() - interval '16 minutes',
                    retry_at = clock_timestamp() - interval '1 second'
                WHERE order_id=? AND operation='START'
                """, id);
        try {
            commands.deliverSeat(key);
        } catch (RuntimeException failure) {
            commands.recordFailure(failure);
        }
        var exhausted = db.queryForMap("""
                SELECT status,last_error_code,review_since FROM repair_command
                WHERE order_id=? AND operation='START'
                """, id);
        assertThat(exhausted.get("status")).isEqualTo("NEEDS_REVIEW");
        assertThat(exhausted.get("last_error_code")).isEqualTo("RETRY_EXHAUSTED");
        assertThat(exhausted.get("review_since")).isNotNull();
        assertThat(commands.due()).doesNotContain(key);
        // Restrictions remain active after exhaustion.
        assertThat(commands.pending(id)).isEqualTo("START");
    }

    @Test
    void fc07ConcurrentSyncAndWorkerDeliveriesSerializeWithoutDuplicateStepsOrBlocks() throws Exception {
        UUID id = createAssignedTicket();
        String ref = referenceOf(id);
        db.update("INSERT INTO repair_command(order_id,operation,actor,requested_at,status) VALUES (?,'START',?,now(),'PENDING')",
                id, tech);
        var key = new RepairCommands.Key(id, RepairCommands.Operation.START);

        AtomicInteger seatStartCalls = new AtomicInteger();
        doAnswer(invocation -> {
            seatStartCalls.incrementAndGet();
            Thread.sleep(150);
            return invocation.callRealMethod();
        }).when(seats).startRepair(room, id, tech, ref);

        var ready = new CountDownLatch(2);
        var go = new CountDownLatch(1);
        try (var pool = Executors.newFixedThreadPool(2)) {
            var f1 = pool.submit(() -> {
                ready.countDown();
                go.await(5, TimeUnit.SECONDS);
                commands.deliverSeat(key);
                return "ok";
            });
            var f2 = pool.submit(() -> {
                ready.countDown();
                go.await(5, TimeUnit.SECONDS);
                commands.deliverSeat(key);
                return "ok";
            });
            assertThat(ready.await(5, TimeUnit.SECONDS)).isTrue();
            go.countDown();
            assertThat(f1.get(15, TimeUnit.SECONDS)).isEqualTo("ok");
            assertThat(f2.get(15, TimeUnit.SECONDS)).isEqualTo("ok");
        }

        assertThat(seatStartCalls.get()).isEqualTo(1);
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, id))
                .isEqualTo("IN_PROGRESS");
        assertThat(db.queryForList("SELECT action FROM repair_step WHERE order_id=? ORDER BY seq", String.class, id))
                .containsExactly("REPORTED", "ASSIGNED", "STARTED");
        assertThat(db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE ticket_id=?", Integer.class, id))
                .isEqualTo(1);
    }

    @Test
    void a03ReceiptProtectsAgainstMissingBlockCrossRoomMismatchAndAlreadyFencedStart() {
        // 1. ACCEPT when M1 block is missing (even if release returns normally) -> NEEDS_REVIEW / REPAIR_BLOCK_MISSING
        UUID acceptTicket = createAssignedTicket();
        orders.start(tech, acceptTicket);
        orders.complete(tech, acceptTicket, "完工");
        // Remove block directly in test DB to simulate unexpected missing block on M1 while ticket awaits acceptance.
        db.update("DELETE FROM seat_repair_block WHERE ticket_id=?", acceptTicket);

        assertThatThrownBy(() -> orders.accept(reporter, acceptTicket, 5, "验收"))
                .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                    assertThat(failure.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
                    assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                    assertThat(failure.command().errorCode()).isEqualTo("REPAIR_BLOCK_MISSING");
                });
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, acceptTicket))
                .isEqualTo("AWAITING_ACCEPTANCE");

        // 2. START when ticket already has a block in another room -> NEEDS_REVIEW / REPAIR_ROOM_MISMATCH
        UUID mismatchTicket = createAssignedTicket();
        db.update("INSERT INTO seat_repair_block(ticket_id,room_id,blocked_at,reference) VALUES (?,?,now(),?)",
                mismatchTicket, otherRoom, referenceOf(mismatchTicket));
        assertThatThrownBy(() -> orders.start(tech, mismatchTicket))
                .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                    assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                    assertThat(failure.command().errorCode()).isEqualTo("REPAIR_ROOM_MISMATCH");
                });

        // 3. START when block was already released & fenced -> NEEDS_REVIEW / REPAIR_ALREADY_FENCED
        UUID fencedTicket = createAssignedTicket();
        db.update("INSERT INTO seat_repair_block(ticket_id,room_id,blocked_at,released_at,reference) VALUES (?,?,now(),now(),?)",
                fencedTicket, room, referenceOf(fencedTicket));
        db.update("INSERT INTO seat_cancelled_source(kind,source_id,room_id) VALUES ('REPAIR',?,?)",
                fencedTicket, room);
        assertThatThrownBy(() -> orders.start(tech, fencedTicket))
                .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                    assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                    assertThat(failure.command().errorCode()).isEqualTo("REPAIR_ALREADY_FENCED");
                });
    }

    @Test
    void a06ReviewEnforcesExactOperationRoleAndStateBoundaries() {
        // START review: only assigned technician with REPAIR_WORK
        UUID startTicket = createAssignedTicket();
        String ref = referenceOf(startTicket);
        doThrow(new InternalServiceFailure(HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "denied", false, null))
                .doCallRealMethod()
                .when(seats).startRepair(room, startTicket, tech, ref);
        assertThatThrownBy(() -> orders.start(tech, startTicket)).isInstanceOf(RepairCommandFailure.class);

        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(reporter, startTicket, RepairCommands.Operation.START));
        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(dispatcher, startTicket, RepairCommands.Operation.START));
        assertStatus(HttpStatus.NOT_FOUND, () -> orders.review(outsider, startTicket, RepairCommands.Operation.START));
        assertStatus(HttpStatus.NOT_FOUND, () -> orders.review(otherTech, startTicket, RepairCommands.Operation.START));
        assertStatus(HttpStatus.CONFLICT, () -> orders.review(reporter, startTicket, RepairCommands.Operation.ACCEPT));

        var startReviewed = orders.review(tech, startTicket, RepairCommands.Operation.START);
        assertThat(startReviewed.status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        // Repeating review on SUCCEEDED is rejected with 409.
        assertStatus(HttpStatus.CONFLICT, () -> orders.review(tech, startTicket, RepairCommands.Operation.START));

        // ACCEPT review: only original reporter in AWAITING_ACCEPTANCE
        orders.complete(tech, startTicket, "完工");
        doThrow(new InternalServiceFailure(HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "denied", false, null))
                .doCallRealMethod()
                .when(seats).releaseRepair(room, startTicket, reporter);
        assertThatThrownBy(() -> orders.accept(reporter, startTicket, 5, "ok"))
                .isInstanceOf(RepairCommandFailure.class);
        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(tech, startTicket, RepairCommands.Operation.ACCEPT));
        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(dispatcher, startTicket, RepairCommands.Operation.ACCEPT));
        var acceptReviewed = orders.review(reporter, startTicket, RepairCommands.Operation.ACCEPT);
        assertThat(acceptReviewed.status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, startTicket))
                .isEqualTo("CLOSED");

        // NOTIFY review: only room-scoped dispatcher
        UUID notifyTicket = createAssignedTicket();
        orders.start(tech, notifyTicket);
        UUID missingApp = UUID.randomUUID();
        db.update(con -> {
            var ps = con.prepareStatement("""
                    INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids,status)
                    VALUES (?,'NOTIFY',?,now(),?,'NEEDS_REVIEW')
                    """);
            ps.setObject(1, notifyTicket);
            ps.setString(2, tech);
            ps.setArray(3, con.createArrayOf("uuid", new UUID[] {missingApp}));
            return ps;
        });
        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(reporter, notifyTicket, RepairCommands.Operation.NOTIFY));
        assertStatus(HttpStatus.FORBIDDEN, () -> orders.review(tech, notifyTicket, RepairCommands.Operation.NOTIFY));
        assertStatus(HttpStatus.NOT_FOUND, () -> orders.review(outsider, notifyTicket, RepairCommands.Operation.NOTIFY));
        // Authorized dispatcher CAN trigger NOTIFY review; because application is still missing, it stays NEEDS_REVIEW (never falsely SUCCEEDED).
        var notifyReviewed = orders.review(dispatcher, notifyTicket, RepairCommands.Operation.NOTIFY);
        assertThat(notifyReviewed.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(notifyReviewed.errorCode()).isEqualTo("M2_APPLICATION_MISSING");
        assertThat(db.queryForObject(
                "SELECT count(*) FROM audit_event WHERE resource_type='REPAIR' AND resource_id=? AND action='COMMAND_REVIEWED'",
                Integer.class, notifyTicket.toString())).isEqualTo(1);
    }

    @Test
    void a04CommandViewCanRetryIsViewerSpecificAndNotifyIsIndependent() {
        UUID startTicket = createAssignedTicket();
        String startRef = referenceOf(startTicket);
        doThrow(new InternalServiceFailure(HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "denied", false, null))
                .when(seats).startRepair(room, startTicket, tech, startRef);
        assertThatThrownBy(() -> orders.start(tech, startTicket))
                .isInstanceOf(RepairCommandFailure.class);

        var technicianView = orders.list(tech).stream()
                .filter(ticket -> ticket.id().equals(startTicket)).findFirst().orElseThrow();
        var reporterView = orders.list(reporter).stream()
                .filter(ticket -> ticket.id().equals(startTicket)).findFirst().orElseThrow();
        var dispatcherView = orders.list(dispatcher).stream()
                .filter(ticket -> ticket.id().equals(startTicket)).findFirst().orElseThrow();
        assertThat(technicianView.command().needsReview()).isTrue();
        assertThat(technicianView.command().canRetry()).isTrue();
        assertThat(technicianView.command().nextRetryAt()).isNull();
        assertThat(reporterView.command().needsReview()).isTrue();
        assertThat(reporterView.command().canRetry()).isFalse();
        assertThat(dispatcherView.command().canRetry()).isFalse();

        reset(seats);
        UUID acceptTicket = createAssignedTicket();
        orders.start(tech, acceptTicket);
        orders.complete(tech, acceptTicket, "complete");
        doThrow(new InternalServiceFailure(HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "denied", false, null))
                .when(seats).releaseRepair(room, acceptTicket, reporter);
        assertThatThrownBy(() -> orders.accept(reporter, acceptTicket, 5, "ok"))
                .isInstanceOf(RepairCommandFailure.class);
        assertThat(orders.list(reporter).stream()
                .filter(ticket -> ticket.id().equals(acceptTicket)).findFirst().orElseThrow()
                .command().canRetry()).isTrue();
        assertThat(orders.list(tech).stream()
                .filter(ticket -> ticket.id().equals(acceptTicket)).findFirst().orElseThrow()
                .command().canRetry()).isFalse();

        reset(seats);
        UUID notifyTicket = createAssignedTicket();
        orders.start(tech, notifyTicket);
        orders.complete(tech, notifyTicket, "complete");
        orders.accept(reporter, notifyTicket, 5, "accepted");
        UUID missingApplication = UUID.randomUUID();
        db.update(con -> {
            var ps = con.prepareStatement("""
                    INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids,status)
                    VALUES (?,'NOTIFY',?,now(),?,'NEEDS_REVIEW')
                    """);
            ps.setObject(1, notifyTicket);
            ps.setString(2, tech);
            ps.setArray(3, con.createArrayOf("uuid", new UUID[] {missingApplication}));
            return ps;
        });

        var closedDispatcher = orders.list(dispatcher).stream()
                .filter(ticket -> ticket.id().equals(notifyTicket)).findFirst().orElseThrow();
        assertThat(closedDispatcher.status()).isEqualTo(RepairOrders.State.CLOSED);
        assertThat(closedDispatcher.pendingAction()).isNull();
        assertThat(closedDispatcher.command().status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        assertThat(closedDispatcher.command().nextRetryAt()).isNull();
        assertThat(closedDispatcher.notificationCommand()).isNotNull();
        assertThat(closedDispatcher.notificationCommand().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(closedDispatcher.notificationCommand().canRetry()).isTrue();
        assertThat(closedDispatcher.notificationCommand().nextRetryAt()).isNull();
        assertThat(orders.list(reporter).stream()
                .filter(ticket -> ticket.id().equals(notifyTicket)).findFirst().orElseThrow()
                .notificationCommand()).isNull();
        assertThat(orders.list(tech).stream()
                .filter(ticket -> ticket.id().equals(notifyTicket)).findFirst().orElseThrow()
                .notificationCommand()).isNull();

        var reviewed = orders.review(dispatcher, notifyTicket, RepairCommands.Operation.NOTIFY);
        assertThat(reviewed.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(reviewed.canRetry()).isTrue();

        db.update("""
                UPDATE repair_command SET status='REJECTED',retry_at=clock_timestamp()
                WHERE order_id=? AND operation='START'
                """, startTicket);
        var rejected = orders.list(tech).stream()
                .filter(ticket -> ticket.id().equals(startTicket)).findFirst().orElseThrow();
        assertThat(rejected.pendingAction()).isNull();
        assertThat(rejected.command().status()).isEqualTo(RepairCommandStatus.REJECTED);
        assertThat(rejected.command().nextRetryAt()).isNull();
        assertThat(rejected.command().canRetry()).isFalse();
        assertThat(rejected.canStart()).isTrue();
    }

    private static void assertStatus(HttpStatus expected, Runnable action) {
        assertThatThrownBy(action::run)
                .isInstanceOfSatisfying(ResponseStatusException.class,
                        ex -> assertThat(ex.getStatusCode()).isEqualTo(expected));
    }

    private static void respond(
            com.sun.net.httpserver.HttpExchange exchange, int status, String body, String retryAfter)
            throws IOException {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        if (retryAfter != null) exchange.getResponseHeaders().set("Retry-After", retryAfter);
        exchange.sendResponseHeaders(status, bytes.length);
        exchange.getResponseBody().write(bytes);
        exchange.close();
    }

    @Test
    void a03PureFenceWithoutBlockCannotBeTreatedAsStartSuccess() {
        UUID ticket = createAssignedTicket();
        db.update("""
                INSERT INTO seat_cancelled_source(kind,source_id,room_id)
                VALUES ('REPAIR',?,?)
                """, ticket, room);

        assertThatThrownBy(() -> orders.start(tech, ticket))
                .isInstanceOfSatisfying(RepairCommandFailure.class, failure -> {
                    assertThat(failure.command().status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
                    assertThat(failure.command().errorCode()).isEqualTo("REPAIR_ALREADY_FENCED");
                });
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, ticket))
                .isEqualTo("ASSIGNED");
        assertThat(db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE ticket_id=?",
                Integer.class, ticket)).isZero();
    }
}
