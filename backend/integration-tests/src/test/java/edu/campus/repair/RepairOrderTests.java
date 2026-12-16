package edu.campus.repair;

import static org.assertj.core.api.Assertions.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

import edu.campus.contract.SeatAllocations;
import edu.campus.transport.InternalServiceFailure;
import static org.mockito.Mockito.*;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;

import org.springframework.web.server.ResponseStatusException;

@SpringBootTest(properties={"CAMPUS_REPAIR_RESPONSE_MINUTES=10", "CAMPUS_REPAIR_RESOLUTION_MINUTES=30"})
@ActiveProfiles("test")
@AutoConfigureMockMvc
class RepairOrderTests {
    private static final Instant NOW = Instant.parse("2030-02-05T03:00:00Z");

    static class TestClock extends Clock {
        final AtomicReference<Instant> now = new AtomicReference<>(NOW);
        public Instant instant() { return now.get(); }
        public ZoneId getZone() { return ZoneOffset.UTC; }
        public Clock withZone(ZoneId zone) { return Clock.fixed(instant(), zone); }
    }

    @TestConfiguration
    static class TimeConfig {
        @Bean @Primary TestClock repairClock() { return new TestClock(); }
    }

    @Autowired RepairOrders orders;
    @Autowired TestClock clock;
    @Autowired JdbcTemplate db;
    @Autowired MockMvc http;
    @Autowired RepairCommands commands;
    @MockitoSpyBean SeatAllocations seats;
    private String room, reporter, dispatcher, tech, other;

    @BeforeEach
    void setup() {
        clock.now.set(NOW);
        String suffix = UUID.randomUUID().toString().substring(0,8);
        room = "repair-room-" + suffix;
        reporter = account("reporter-" + suffix, "CS");
        dispatcher = account("dispatch-" + suffix, "CS");
        tech = account("technician-" + suffix, "CS");
        other = account("other-" + suffix, "ART");
        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)",
                room, room);
        grant(dispatcher, "物业调度");
        grant(tech, "维修人员");
    }

    private String account(String user, String dept) {
        db.update("INSERT INTO identity_account VALUES (?,?,?,'STAFF','disabled')", user, user, dept);
        return user;
    }

    private void grant(String user, String role) {
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,'ROOM',?)",
                user, role, room);
    }

    private void revoke(String user, String role) {
        db.update("DELETE FROM access_grant WHERE username=? AND role_name=? AND scope_value=?", user, role, room);
    }

    private UUID report() {
        return orders.report(reporter, room, "照明持续闪烁").id();
    }

    private UUID assign() {
        UUID id = report();
        orders.assign(dispatcher, id, tech);
        return id;
    }

    private int activeHolds() {
        return db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE room_id=? AND released_at IS NULL",
                Integer.class, room);
    }

    private List<String> actions(UUID id) {
        return db.queryForList("SELECT action FROM repair_step WHERE order_id=? ORDER BY seq", String.class, id);
    }

    private int alertMail(UUID id, String user) {
        return db.queryForObject("SELECT count(*) FROM notification_outbox WHERE business_key LIKE ? AND username=?",
                Integer.class, "repair:" + id + ":escalation:%", user);
    }

    private void denied(HttpStatus status, Runnable action) {
        assertThatThrownBy(action::run).isInstanceOfSatisfying(ResponseStatusException.class,
                ex -> assertThat(ex.getStatusCode()).isEqualTo(status));
    }

    @Test
    void repairStaysBlockedThroughReworkAndEachTicketReleasesOnlyItsOwnRoomHold() {
        UUID first = assign();
        UUID second = assign();
        assertThat(activeHolds()).isZero();
        assertThat(orders.start(tech, first).canComplete()).isTrue();
        orders.start(tech, second);
        assertThat(activeHolds()).isEqualTo(2);
        assertThat(orders.complete(tech, first, "更新电源").status())
                .isEqualTo(RepairOrders.State.AWAITING_ACCEPTANCE);
        denied(HttpStatus.BAD_REQUEST, () -> orders.returnForRepair(reporter, first, " "));
        assertThat(orders.returnForRepair(reporter, first, "仍闪烁").status())
                .isEqualTo(RepairOrders.State.IN_PROGRESS);
        assertThat(activeHolds()).isEqualTo(2);
        orders.complete(tech, first, "更换整灯");
        denied(HttpStatus.BAD_REQUEST, () -> orders.accept(reporter, first, 6, "越界"));
        denied(HttpStatus.FORBIDDEN, () -> orders.accept(tech, first, 5, "代验收"));
        var accepted = orders.accept(reporter, first, 5, "已恢复");
        assertThat(accepted.status()).isEqualTo(RepairOrders.State.CLOSED);
        assertThat(accepted.evaluation()).isEqualTo("已恢复");
        assertThat(accepted.rating()).isEqualTo(5);
        assertThat(accepted.reporter()).isEqualTo(reporter);
        assertThat(activeHolds()).isOne();
        denied(HttpStatus.CONFLICT, () -> orders.accept(reporter, first, 5, "再次验收"));
        orders.complete(tech, second, "完成");
        orders.accept(reporter, second, 4, null);
        assertThat(activeHolds()).isZero();
        assertThat(actions(first)).containsExactly("REPORTED","ASSIGNED","STARTED","COMPLETED","RETURNED",
                "COMPLETED","ACCEPTED");
    }

    @Test
    void permissionsAndOwnershipAreRecheckedOnDirectHttpCallsAndRevokedAssignmentsCanBeRerouted() throws Exception {
        UUID id = report();
        http.perform(get("/api/repairs")).andExpect(status().isUnauthorized());
        http.perform(post("/api/repairs").with(user(other)).with(csrf()).contentType("application/json")
                .content("{\"roomId\":\"" + room + "\",\"description\":\"故障\"}"))
                .andExpect(status().isForbidden());
        http.perform(get("/api/repairs").with(user(other))).andExpect(jsonPath("$").isEmpty());
        http.perform(post("/api/repairs/{id}/start", id).with(user(other)).with(csrf()))
                .andExpect(status().isNotFound());
        http.perform(get("/api/repairs/{id}/technicians", id).with(user(reporter)))
                .andExpect(status().isForbidden());
        assertThat(orders.technicians(dispatcher, id)).contains(tech).doesNotContain(other);
        denied(HttpStatus.BAD_REQUEST, () -> orders.assign(dispatcher, id, other));
        http.perform(post("/api/repairs/{id}/assign", id).with(user(dispatcher)))
                .andExpect(status().isForbidden());
        orders.assign(dispatcher, id, tech);
        orders.start(tech, id);
        revoke(tech, "维修人员");
        assertThat(orders.list(tech)).isEmpty();
        denied(HttpStatus.NOT_FOUND, () -> orders.complete(tech, id, "已经完工"));
        grant(other, "维修人员");
        var rerouted = orders.assign(dispatcher, id, other);
        assertThat(rerouted.status()).isEqualTo(RepairOrders.State.IN_PROGRESS);
        assertThat(rerouted.deadline()).isEqualTo(NOW.plusSeconds(1800));
        orders.complete(other,id,"已处理");
        http.perform(post("/api/repairs/{id}/accept", id).with(user(reporter)).with(csrf())
                .contentType("application/json").content("{\"rating\":4.5}")).andExpect(status().isBadRequest());
        http.perform(post("/api/repairs/{id}/accept", id).with(user(reporter)).with(csrf())
                .contentType("application/json").content("{\"rating\":4,\"note\":\"已验收\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.rating").value(4))
                .andExpect(jsonPath("$.status").value("CLOSED"));
    }

    @Test
    void responseAndEachResolutionCycleEscalateAtTheirDeadlineExactlyOnce() {
        UUID id = assign();
        clock.now.set(NOW.plusSeconds(599));
        assertThat(orders.due(clock.instant())).doesNotContain(id);
        clock.now.set(NOW.plusSeconds(600));
        assertThat(orders.due(clock.instant())).contains(id);
        orders.escalate(id);
        orders.escalate(id);
        assertThat(orders.due(clock.instant())).doesNotContain(id);
        assertThat(alertMail(id,dispatcher)).isOne();
        orders.start(tech,id);
        clock.now.set(clock.instant().plusSeconds(1800));
        // The resolver completes at the deadline just before the scanner takes the lock.
        orders.complete(tech, id, "第一次完工");
        orders.escalate(id);
        assertThat(alertMail(id,dispatcher)).isEqualTo(2);
        clock.now.set(clock.instant().plusSeconds(7200));
        assertThat(orders.due(clock.instant())).doesNotContain(id);
        var rework = orders.returnForRepair(reporter,id,"仍需调整");
        assertThat(rework.deadline()).isEqualTo(clock.instant().plusSeconds(1800));
        clock.now.set(rework.deadline());
        orders.escalate(id);
        orders.retryAlerts(id);
        orders.complete(tech,id,"第二次完工");
        orders.accept(reporter,id,4,"");
        assertThat(alertMail(id,dispatcher)).isEqualTo(3);
        assertThat(alertMail(id,other)).isZero();
        assertThat(actions(id)).containsExactly("REPORTED","ASSIGNED","RESPONSE_ESCALATED","STARTED",
                "RESOLUTION_ESCALATED","COMPLETED","RETURNED","RESOLUTION_ESCALATED","COMPLETED","ACCEPTED");
    }

    @Test
    void dispatchCanReturnThenInspectWithoutScoringAndOnlyTheReporterCanRateOnce() throws Exception {
        UUID id = assign();
        orders.start(tech, id);
        var waiting = orders.complete(tech, id, "更换灯管");
        assertThat(waiting.deadline()).isEqualTo(NOW.plusSeconds(86400));
        var dispatchView = orders.list(dispatcher).stream().filter(v -> v.id().equals(id)).findFirst().orElseThrow();
        assertThat(dispatchView.canAccept()).isTrue();
        assertThat(dispatchView.dispatchAcceptance()).isTrue();
        assertThat(dispatchView.acceptanceOverdue()).isFalse();
        denied(HttpStatus.BAD_REQUEST, () -> orders.accept(dispatcher, id, null, " "));
        denied(HttpStatus.FORBIDDEN, () -> orders.accept(dispatcher, id, 5, "代评"));
        denied(HttpStatus.BAD_REQUEST, () -> orders.returnForRepair(dispatcher, id, ""));
        denied(HttpStatus.CONFLICT, () -> orders.rate(reporter, id, 5, ""));
        grant(tech, "物业调度");
        denied(HttpStatus.FORBIDDEN, () -> orders.accept(tech, id, null, "自验"));
        denied(HttpStatus.FORBIDDEN, () -> orders.returnForRepair(tech, id, "自退"));
        revoke(tech, "物业调度");
        revoke(dispatcher, "物业调度");
        denied(HttpStatus.NOT_FOUND, () -> orders.accept(dispatcher, id, null, "越权"));
        denied(HttpStatus.NOT_FOUND, () -> orders.returnForRepair(dispatcher, id, "越权"));
        grant(dispatcher, "物业调度");
        clock.now.set(NOW.plusSeconds(300));
        var returned = orders.returnForRepair(dispatcher, id, "开关异常");
        assertThat(returned.status()).isEqualTo(RepairOrders.State.IN_PROGRESS);
        assertThat(activeHolds()).isOne();
        var again = orders.complete(tech, id, "更换开关");
        assertThat(again.deadline()).isEqualTo(clock.instant().plusSeconds(86400));
        clock.now.set(again.deadline().minusSeconds(1));
        assertThat(orders.due(clock.instant())).doesNotContain(id);
        clock.now.set(again.deadline());
        assertThat(orders.due(clock.instant())).contains(id);
        orders.escalate(id);
        orders.escalate(id);
        assertThat(alertMail(id, dispatcher)).isOne();
        assertThat(activeHolds()).isOne();
        http.perform(get("/api/repairs").with(user(dispatcher)))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].acceptanceOverdue").value(true));
        http.perform(post("/api/repairs/{id}/accept", id).with(user(dispatcher)).with(csrf())
                .contentType("application/json").content("{\"note\":\"现场复测通过\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.status").value("CLOSED"))
                .andExpect(jsonPath("$.rating").isEmpty()).andExpect(jsonPath("$.canRate").value(false));
        assertThat(activeHolds()).isZero();
        orders.accept(dispatcher, id, null, "现场复测通过");
        denied(HttpStatus.CONFLICT, () -> orders.returnForRepair(reporter, id, "迟到的返修"));
        denied(HttpStatus.FORBIDDEN, () -> orders.rate(dispatcher, id, 5, ""));
        denied(HttpStatus.BAD_REQUEST, () -> orders.rate(reporter, id, 0, ""));
        assertThat(orders.list(reporter).getFirst().canRate()).isTrue();
        http.perform(post("/api/repairs/{id}/rate", id).with(user(reporter)).with(csrf())
                .contentType("application/json").content("{\"rating\":4,\"note\":\"照明恢复\"}"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.rating").value(4))
                .andExpect(jsonPath("$.canRate").value(false));
        denied(HttpStatus.CONFLICT, () -> orders.rate(reporter, id, 1, ""));
        assertThat(db.queryForObject("SELECT dispatcher_note FROM repair_order WHERE id=?", String.class, id))
                .isEqualTo("现场复测通过");
        assertThat(db.queryForList("""
                SELECT actor || ':' || action FROM audit_event WHERE resource_type='REPAIR' AND resource_id=?
                AND action IN ('DISPATCH_RETURNED','ACCEPTANCE_ESCALATED','DISPATCH_ACCEPTED','RATED')
                """, String.class, id.toString())).containsExactlyInAnyOrder(dispatcher + ":DISPATCH_RETURNED",
                "system:ACCEPTANCE_ESCALATED", dispatcher + ":DISPATCH_ACCEPTED", reporter + ":RATED");
    }

    @Test
    void anUnroutedEscalationIsDeliveredAfterAScopedDispatcherBecomesAvailable() {
        UUID id = report();
        revoke(dispatcher, "物业调度");
        clock.now.set(NOW.plusSeconds(600));
        orders.escalate(id);
        orders.retryAlerts(id);
        assertThat(orders.unrouted()).contains(id);
        assertThat(alertMail(id,dispatcher)).isZero();
        grant(other, "物业调度");
        orders.retryAlerts(id);
        orders.retryAlerts(id);
        assertThat(alertMail(id,other)).isOne();
        assertThat(alertMail(id,dispatcher)).isZero();
        assertThat(orders.unrouted()).doesNotContain(id);
        assertThat(actions(id)).containsExactly("REPORTED","RESPONSE_ESCALATED");
    }

    @Test
    void dispatcherCanRecoverAnOverdueAcceptanceWithoutReplacingTheReportersDecision() {
        UUID id = assign();
        orders.start(tech, id);
        var waiting = orders.complete(tech, id, "更换开关");
        var configuration = new InternalServiceFailure(
                HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "internal authentication mismatch", false, null);
        doThrow(configuration).doCallRealMethod().when(seats).releaseRepair(room, id, reporter);
        denied(HttpStatus.CONFLICT, () -> orders.accept(reporter, id, 4, "已恢复"));
        denied(HttpStatus.FORBIDDEN, () -> orders.review(dispatcher, id, RepairCommands.Operation.ACCEPT));
        clock.now.set(waiting.deadline());
        orders.escalate(id);
        var view = orders.list(dispatcher).getFirst();
        assertThat(view.command().canRetry()).isTrue();
        assertThat(view.canAccept()).isFalse();
        denied(HttpStatus.CONFLICT, () -> orders.returnForRepair(dispatcher, id, "改变决定"));
        denied(HttpStatus.CONFLICT, () -> orders.accept(dispatcher, id, null, "替换原决定"));
        assertThat(activeHolds()).isOne();
        var result = orders.review(dispatcher, id, RepairCommands.Operation.ACCEPT);
        assertThat(result.status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        var closed = orders.list(reporter).getFirst();
        assertThat(closed.rating()).isEqualTo(4);
        assertThat(closed.evaluation()).isEqualTo("已恢复");
        assertThat(activeHolds()).isZero();
        assertThat(db.queryForList("""
                SELECT actor || ':' || action FROM audit_event WHERE resource_type='REPAIR' AND resource_id=?
                AND action IN ('COMMAND_REVIEWED','ACCEPTED')
                """, String.class, id.toString())).containsExactlyInAnyOrder(
                dispatcher + ":COMMAND_REVIEWED", reporter + ":ACCEPTED");
    }

    @Test
    void simultaneousAcceptanceAndReturnCommitOneDecisionAndKeepTheMatchingRoomState() throws Exception {
        competeAcceptanceAndReturn(reporter);
    }

    @Test
    void simultaneousReporterAcceptanceAndDispatcherReturnCommitOneDecision() throws Exception {
        competeAcceptanceAndReturn(dispatcher);
    }

    private void competeAcceptanceAndReturn(String returningUser) throws Exception {
        UUID id = assign();
        orders.start(tech,id);
        orders.complete(tech,id,"已完工");
        var ready = new CountDownLatch(2);
        var start = new CountDownLatch(1);
        var pool = Executors.newFixedThreadPool(2);
        try {
            var accepted = pool.submit(compete(ready,start, () -> orders.accept(reporter,id,5,"通过")));
            var returned = pool.submit(compete(ready,start, () -> orders.returnForRepair(returningUser,id,"需返修")));
            assertThat(ready.await(5,TimeUnit.SECONDS)).isTrue();
            start.countDown();
            assertThat(List.of(accepted.get(10,TimeUnit.SECONDS), returned.get(10,TimeUnit.SECONDS)))
                    .containsExactlyInAnyOrder(true,false);
        } finally {
            start.countDown();
            pool.shutdownNow();
        }
        boolean closed = actions(id).contains("ACCEPTED");
        assertThat(actions(id)).hasSize(5);
        assertThat(activeHolds()).isEqualTo(closed ? 0 : 1);
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?", String.class, id))
                .isEqualTo(closed ? "CLOSED" : "IN_PROGRESS");
    }

    private Callable<Boolean> compete(CountDownLatch ready, CountDownLatch start, Runnable action) {
        return () -> {
            ready.countDown();
            if (!start.await(5,TimeUnit.SECONDS)) throw new AssertionError("Concurrent start timed out");
            try {
                action.run();
                return true;
            } catch (ResponseStatusException e) {
                assertThat(e.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
                return false;
            }
        };
    }

    @Test
    void committedSeatHoldSurvivesALostReplyAndRecoveryNeverDuplicatesTheTransition() {
        UUID id = assign();
        String ref = db.queryForObject("SELECT reference FROM repair_order WHERE id=?",String.class,id);
        var unavailable = new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE);
        doThrow(unavailable).doCallRealMethod().when(seats).startRepair(room,id,tech,ref);
        denied(HttpStatus.SERVICE_UNAVAILABLE, () -> orders.start(tech,id));
        assertThat(orders.list(reporter).getFirst().pendingAction()).isEqualTo("START");
        denied(HttpStatus.CONFLICT, () -> orders.complete(tech,id,"重复操作"));
        assertThat(actions(id)).containsExactly("REPORTED","ASSIGNED");

        // M1 has committed the block; the repair process restarts with only its durable command.
        seats.startRepair(room,id,tech,ref);
        assertThat(activeHolds()).isOne();
        var start = new RepairCommands.Key(id,RepairCommands.Operation.START);
        commands.deliverSeat(start);
        commands.deliverSeat(start);
        assertThat(orders.list(reporter).getFirst().pendingAction()).isNull();
        assertThat(actions(id)).containsExactly("REPORTED","ASSIGNED","STARTED");
        assertThat(db.queryForObject("""
                SELECT count(*) FROM audit_event WHERE resource_type='REPAIR' AND resource_id=?
                AND action='ROOM_BLOCKED'
                """,Integer.class,id.toString())).isOne();

        orders.complete(tech,id,"已修复");
        doThrow(unavailable).doCallRealMethod().when(seats).releaseRepair(room,id,reporter);
        denied(HttpStatus.SERVICE_UNAVAILABLE, () -> orders.accept(reporter,id,5,"确认"));
        denied(HttpStatus.CONFLICT, () -> orders.returnForRepair(reporter,id,"变更决定"));
        assertThat(orders.list(reporter).getFirst().pendingAction()).isEqualTo("ACCEPT");
        seats.releaseRepair(room,id,reporter);
        var accept = new RepairCommands.Key(id,RepairCommands.Operation.ACCEPT);
        commands.deliverSeat(accept);
        assertThat(orders.accept(reporter,id,5,"确认").status()).isEqualTo(RepairOrders.State.CLOSED);
        assertThat(activeHolds()).isZero();
        assertThat(actions(id)).containsExactly("REPORTED","ASSIGNED","STARTED","COMPLETED","ACCEPTED");
    }

    @Test
    void reviewRechecksWithTheOriginalTechnicianAndKeepsTheCommandAudited() throws Exception {
        UUID id = assign();
        String ref = db.queryForObject("SELECT reference FROM repair_order WHERE id=?",String.class,id);
        var configuration = new InternalServiceFailure(
                HttpStatus.FORBIDDEN, "M1_FORBIDDEN", "internal authentication mismatch", false, null);
        doThrow(configuration).doCallRealMethod().when(seats).startRepair(room,id,tech,ref);

        denied(HttpStatus.CONFLICT, () -> orders.start(tech,id));
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """,String.class,id)).isEqualTo("NEEDS_REVIEW");
        http.perform(post("/api/repairs/{id}/start",id).with(user(tech)).with(csrf()))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value("COMMAND_NEEDS_REVIEW"))
                .andExpect(jsonPath("$.status").value("NEEDS_REVIEW"))
                .andExpect(jsonPath("$.needsReview").value(true))
                .andExpect(jsonPath("$.retryable").value(false));
        denied(HttpStatus.FORBIDDEN, () -> orders.review(dispatcher,id,RepairCommands.Operation.START));

        var reviewed = orders.review(tech,id,RepairCommands.Operation.START);
        assertThat(reviewed.status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        assertThat(orders.list(reporter).getFirst().status()).isEqualTo(RepairOrders.State.IN_PROGRESS);
        assertThat(actions(id)).contains("COMMAND_REVIEWED", "STARTED");
        assertThat(db.queryForObject("""
                SELECT count(*) FROM audit_event WHERE resource_type='REPAIR' AND resource_id=?
                AND action='COMMAND_REVIEWED'
                """,Integer.class,id.toString())).isOne();
    }

    @Test
    void lateFailureCannotOverwriteASuccessfulCommand() {
        UUID id = assign();
        orders.start(tech,id);
        var key = new RepairCommands.Key(id,RepairCommands.Operation.START);
        long token = db.queryForObject("""
                SELECT fencing_token FROM repair_command WHERE order_id=? AND operation='START'
                """,Long.class,id);
        var view = commands.recordFailure(new RepairCommands.DeliveryFailure(
                key,1,token,clock.instant().minusSeconds(1),
                new InternalServiceFailure(HttpStatus.SERVICE_UNAVAILABLE,
                        "M1_UNAVAILABLE","late failure",true,null)));
        assertThat(view.status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """,String.class,id)).isEqualTo("SUCCEEDED");
    }

    @Test
    void retrySchedulingUsesDatabaseTimeInsteadOfTheBusinessDemoClock() {
        UUID id = assign();
        String ref = db.queryForObject("SELECT reference FROM repair_order WHERE id=?",String.class,id);
        clock.now.set(Instant.parse("2020-01-01T00:00:00Z"));
        doThrow(new InternalServiceFailure(HttpStatus.SERVICE_UNAVAILABLE,
                "M1_UNAVAILABLE","offline",true,null))
                .doCallRealMethod().when(seats).startRepair(room,id,tech,ref);

        denied(HttpStatus.SERVICE_UNAVAILABLE, () -> orders.start(tech,id));
        var key = new RepairCommands.Key(id,RepairCommands.Operation.START);
        assertThat(commands.due()).doesNotContain(key);
        assertThat(db.queryForObject("""
                SELECT retry_at > clock_timestamp() FROM repair_command
                WHERE order_id=? AND operation='START'
                """,Boolean.class,id)).isTrue();
    }

    @Test
    void notifyFailureDoesNotRollbackOrBlockTheCompletedRepairTransition() {
        UUID id = assign();
        orders.start(tech,id);
        UUID application = UUID.randomUUID();
        db.update(connection -> {
            var statement = connection.prepareStatement("""
                    INSERT INTO repair_command(order_id,operation,actor,requested_at,application_ids,status)
                    VALUES (?,'NOTIFY',?,?,?,'PENDING')
                    """);
            statement.setObject(1,id);
            statement.setString(2,tech);
            statement.setTimestamp(3,Timestamp.from(clock.instant()));
            statement.setArray(4,connection.createArrayOf("uuid",new UUID[]{application}));
            return statement;
        });
        var key = new RepairCommands.Key(id,RepairCommands.Operation.NOTIFY);
        try {
            commands.deliverNotice(key);
            fail("Expected a durable notify failure");
        } catch (RuntimeException failure) {
            commands.recordFailure(failure);
        }
        assertThat(db.queryForObject("SELECT status FROM repair_order WHERE id=?",String.class,id))
                .isEqualTo("IN_PROGRESS");
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='NOTIFY'
                """,String.class,id)).isEqualTo("NEEDS_REVIEW");
        assertThat(orders.list(reporter).getFirst().pendingAction()).isNull();
    }
}
