package edu.campus.approval;

import edu.campus.contract.SeatAllocations;
import static org.assertj.core.api.Assertions.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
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

import java.time.*;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;

@SpringBootTest(properties = "CAMPUS_APPROVAL_TIMEOUT_MINUTES=60")
@ActiveProfiles("test")
@AutoConfigureMockMvc
class ApplicationWorkflowTests {
    private static final Instant NOW = Instant.parse("2030-01-07T01:00:00Z");
    private static final LocalDate DAY = LocalDate.of(2030, 1, 7);

    static class MutableClock extends Clock {
        final AtomicReference<Instant> instant = new AtomicReference<>(NOW);

        @Override
        public Instant instant() {
            return instant.get();
        }

        @Override
        public ZoneId getZone() {
            return ZoneId.of("Asia/Shanghai");
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return Clock.fixed(instant(), zone);
        }
    }

    @TestConfiguration
    static class TimeConfig {
        @Bean
        @Primary
        MutableClock workflowClock() {
            return new MutableClock();
        }
    }

    @Autowired ApplicationWorkflow flow;
    @Autowired SeatAllocations allocations;
    @Autowired MutableClock clock;
    @Autowired JdbcTemplate db;
    @Autowired MockMvc http;
    private String room, applicant, dept, venue, student, other;

    @BeforeEach
    void setUp() {
        clock.instant.set(NOW);
        String suffix = UUID.randomUUID().toString().substring(0, 8);
        room = "app-room-" + suffix;
        applicant = account("app-" + suffix, "STAFF", "CS");
        dept = account("dept-" + suffix, "STAFF", "CS");
        venue = account("venue-" + suffix, "STAFF", "CS");
        other = account("other-" + suffix, "STAFF", "ART");
        student = account("student-" + suffix, "STUDENT", "CS");
        db.update(
                "INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES"
                        + " (?,?,'CS',8,22)",
                room,
                room);
        db.update(
                "INSERT INTO seat_catalog(id,room_id,label,outlet) VALUES (?,?,'S1','NONE')",
                room + "-1",
                room);
        grant(applicant, "教室申请", "ALL", "");
        grant(dept, "院系审批", "DEPARTMENT", "CS");
        grant(venue, "场地审批", "ROOM", room);
        grant(other, "院系审批", "DEPARTMENT", "ART");
    }

    private String account(String name, String type, String department) {
        db.update(
                "INSERT INTO identity_account(username,display_name,department,role,password_hash)"
                        + " VALUES (?,?,?,?,'disabled')",
                name,
                name,
                department,
                type);
        return name;
    }

    private void grant(String user, String role, String scope, String value) {
        db.update(
                "INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,?,?)",
                user,
                role,
                scope,
                value);
    }

    private ApplicationWorkflow.View submit(int start, int end) {
        return flow.submit(
                applicant, new ApplicationWorkflow.Submission(room, DAY, start, end, "组会"));
    }

    private ApplicationWorkflow.View approve(String reviewer, UUID id) {
        return flow.decide(reviewer, id, new ApplicationWorkflow.Decision("APPROVE", ""));
    }

    private void blocked(
            HttpStatus expected, org.assertj.core.api.ThrowableAssert.ThrowingCallable call) {
        assertThatThrownBy(call)
                .isInstanceOfSatisfying(
                        ResponseStatusException.class,
                        e -> assertThat(e.getStatusCode()).isEqualTo(expected));
    }

    private int book(int start, int end) throws Exception {
        String json =
                """
                {"seatId":"%s","date":"%s","startHour":%d,"endHour":%d}
                """
                        .formatted(room + "-1", DAY, start, end);
        return http.perform(
                        post("/api/reservations")
                                .with(user(student))
                                .with(csrf())
                                .contentType("application/json")
                                .content(json))
                .andReturn()
                .getResponse()
                .getStatus();
    }

    @Test
    void openingScheduleAndPersonalHistoryAreScopedToTheCaller() throws Exception {
        var choice = flow.choices(student).stream().filter(r -> r.id().equals(room)).findFirst().orElseThrow();
        assertThat(choice.openHour()).isEqualTo(8);
        assertThat(choice.closeHour()).isEqualTo(22);
        assertThat(choice.weekdays()).contains(DAY.getDayOfWeek().getValue());
        blocked(HttpStatus.BAD_REQUEST, () -> submit(7, 9));
        blocked(HttpStatus.BAD_REQUEST, () -> submit(21, 23));
        var application = submit(21, 22);
        assertThat(flow.list(dept)).extracting(ApplicationWorkflow.View::id).contains(application.id());
        http.perform(get("/api/room-applications?mine=true").with(user(dept)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.length()").value(0));
        http.perform(get("/api/room-applications?mine=true").with(user(applicant)))
                .andExpect(status().isOk()).andExpect(jsonPath("$[0].id").value(application.id().toString()));
    }

    @Test
    void sequentialDecisionsAreScopedAndGrantExactlyTheRequestedInterval() throws Exception {
        var request = submit(11, 13);
        blocked(
                HttpStatus.FORBIDDEN,
                () ->
                        flow.submit(
                                dept,
                                new ApplicationWorkflow.Submission(room, DAY, 15, 16, "活动")));
        assertThat(flow.list(other)).isEmpty();
        blocked(HttpStatus.NOT_FOUND, () -> approve(other, request.id()));
        blocked(HttpStatus.FORBIDDEN, () -> approve(venue, request.id()));
        grant(applicant, "院系审批", "ALL", "");
        blocked(HttpStatus.FORBIDDEN, () -> approve(applicant, request.id()));
        assertThat(approve(dept, request.id()).status()).isEqualTo("VENUE_PENDING");
        var done = approve(venue, request.id());
        assertThat(done.status()).isEqualTo("APPROVED");
        assertThat(done.steps())
                .extracting(ApplicationWorkflow.Step::action)
                .containsExactly("SUBMITTED", "DEPT_APPROVED", "APPROVED");
        assertThat(book(12, 13)).isEqualTo(409);
        assertThat(book(13, 14)).isEqualTo(201);
        blocked(HttpStatus.CONFLICT, () -> approve(venue, request.id()));
        assertThat(
                        db.queryForObject(
                                "SELECT count(*) FROM notification_outbox WHERE business_key=?",
                                Integer.class,
                                "room-app:" + request.id() + ":APPROVED"))
                .isOne();
    }

    @Test
    void studentCanApplyDirectlyWithinTheirDepartmentAndMustStillAwaitBothReviews() {
        String visitor = account("visitor-" + room, "STUDENT", "ART");
        var form = new ApplicationWorkflow.Submission(room, DAY, 14, 16, "学生研讨");
        assertThat(flow.choices(student)).extracting(ApplicationWorkflow.RoomChoice::id).contains(room);
        assertThat(flow.choices(visitor)).extracting(ApplicationWorkflow.RoomChoice::id).doesNotContain(room);
        blocked(HttpStatus.FORBIDDEN, () -> flow.submit(visitor, form));

        var request = flow.submit(student, form);
        assertThat(request.applicant()).isEqualTo(student);
        assertThat(request.status()).isEqualTo("DEPT_PENDING");
        assertThat(flow.list(student)).extracting(ApplicationWorkflow.View::id).contains(request.id());
        blocked(HttpStatus.FORBIDDEN, () -> approve(student, request.id()));
        assertThat(approve(dept, request.id()).status()).isEqualTo("VENUE_PENDING");
        assertThat(approve(venue, request.id()).status()).isEqualTo("APPROVED");
    }

    @Test
    void roomChoicesReflectDirectoryWhileSubmittedApplicationsKeepTheirLocation() {
        // A legacy classroom can acquire its address after an application was filed.
        var legacy = submit(11, 12);
        String building = "教学楼-" + room;
        db.update("INSERT INTO seat_building(name) VALUES (?)", building);
        db.update("UPDATE seat_room SET building=?, floor=2, room_number='B102' WHERE id=?", building, room);
        var location = flow.choices(student).stream().filter(it -> it.id().equals(room)).findFirst().orElseThrow();
        assertThat(location.building()).isEqualTo(building);
        assertThat(location.floor()).isEqualTo(2);
        assertThat(location.roomNumber()).isEqualTo("B102");
        assertThat(flow.list(applicant)).filteredOn(it -> it.id().equals(legacy.id())).singleElement()
                .extracting(ApplicationWorkflow.View::roomNumber).isEqualTo("B102");

        var submitted = flow.submit(student, new ApplicationWorkflow.Submission(room, DAY, 14, 15, "读书会"));
        db.update("UPDATE seat_room SET room_number='B202' WHERE id=?", room);
        var reviewed = approve(dept, submitted.id());
        assertThat(reviewed.building()).isEqualTo(building);
        assertThat(reviewed.floor()).isEqualTo(2);
        assertThat(reviewed.roomNumber()).isEqualTo("B102");
        assertThat(flow.list(student)).filteredOn(it -> it.id().equals(submitted.id())).singleElement()
                .extracting(ApplicationWorkflow.View::roomNumber).isEqualTo("B102");
        assertThat(flow.choices(student)).filteredOn(it -> it.id().equals(room)).singleElement()
                .extracting(ApplicationWorkflow.RoomChoice::roomNumber).isEqualTo("B202");
    }

    @Test
    void directRequestsAndListsConcealOutOfScopeHistory() throws Exception {
        var submitted = submit(11, 12);
        approve(dept, submitted.id());
        flow.decide(venue, submitted.id(), new ApplicationWorkflow.Decision("REJECT", "课程已安排"));
        assertThat(
                        http.perform(get("/api/room-applications").with(user(other)))
                                .andExpect(status().isOk())
                                .andReturn()
                                .getResponse()
                                .getContentAsString())
                .isEqualTo("[]");
        for (String actor : List.of(student, other)) {
            var expected = actor.equals(student) ? HttpStatus.FORBIDDEN : HttpStatus.NOT_FOUND;
            var responses = new java.util.ArrayList<String>();
            for (UUID id : List.of(submitted.id(), UUID.randomUUID())) {
                var response =
                        http.perform(
                                        post("/api/room-applications/{id}/decisions", id)
                                                .with(user(actor))
                                                .with(csrf())
                                                .contentType("application/json")
                                                .content("{\"decision\":\"APPROVE\"}"))
                                .andExpect(status().is(expected.value()))
                                .andReturn()
                                .getResponse();
                responses.add(response.getContentAsString());
            }
            assertThat(responses.getFirst()).isEqualTo(responses.getLast());
        }
        assertThat(flow.list(applicant).getFirst().reason()).isEqualTo("课程已安排");
    }

    @Test
    void rejectionRequiresReasonAndPreservesAvailability() throws Exception {
        var request = submit(11, 12);
        blocked(
                HttpStatus.BAD_REQUEST,
                () ->
                        flow.decide(
                                dept,
                                request.id(),
                                new ApplicationWorkflow.Decision("REJECT", " ")));
        var end =
                flow.decide(
                        dept, request.id(), new ApplicationWorkflow.Decision("REJECT", "课程安排冲突"));
        assertThat(end.status()).isEqualTo("REJECTED");
        assertThat(end.reason()).isEqualTo("课程安排冲突");
        assertThat(book(11, 12)).isEqualTo(201);
    }

    @Test
    void lateDecisionAndBackgroundExpiryConvergeOnce() {
        var first = submit(11, 12);
        var second = submit(12, 13);
        approve(dept, second.id());
        clock.instant.set(NOW.plusSeconds(3600));
        assertThat(flow.overdue(clock.instant())).contains(first.id(), second.id());
        flow.expire(first.id());
        flow.expire(first.id());
        assertThat(approve(venue, second.id()).status()).isEqualTo("EXPIRED");
        flow.expire(second.id());
        for (var id : List.of(first.id(), second.id())) {
            assertThat(
                            db.queryForObject(
                                    "SELECT count(*) FROM room_application_step WHERE"
                                            + " action='EXPIRED' AND application_id=?",
                                    Integer.class,
                                    id))
                    .isOne();
            assertThat(
                            db.queryForObject(
                                    "SELECT count(*) FROM notification_outbox WHERE business_key=?",
                                    Integer.class,
                                    "room-app:" + id + ":EXPIRED"))
                    .isOne();
        }
    }

    @ParameterizedTest
    @ValueSource(strings = {"departmentChanged", "grantRevoked"})
    void finalApprovalRechecksCurrentEligibilityAndStillAllowsRejection(String change)
            throws Exception {
        var request = submit(11, 12);
        approve(dept, request.id());
        if (change.equals("departmentChanged")) {
            db.update("UPDATE seat_room SET department='ART' WHERE id=?", room);
        } else {
            db.update("DELETE FROM access_grant WHERE username=? AND role_name='教室申请'", applicant);
        }
        var endpoint = "/api/room-applications/{id}/decisions";
        http.perform(
                        post(endpoint, request.id())
                                .with(user(venue))
                                .with(csrf())
                                .contentType("application/json")
                                .content("{\"decision\":\"APPROVE\"}"))
                .andExpect(status().isConflict());
        var current = flow.list(applicant).getFirst();
        assertThat(current.status()).isEqualTo("VENUE_PENDING");
        assertThat(current.steps()).hasSize(2);
        assertThat(
                        db.queryForObject(
                                "SELECT count(*) FROM seat_room_hold WHERE application_id=?",
                                Integer.class,
                                request.id()))
                .isZero();
        assertThat(
                        flow.decide(
                                        venue,
                                        request.id(),
                                        new ApplicationWorkflow.Decision("REJECT", "当前申请范围已变更"))
                                .status())
                .isEqualTo("REJECTED");
    }

    @Test
    void duplicateWholeRoomUseStaysPendingUntilRejection() {
        var first = submit(11, 13);
        var overlap = submit(12, 14);
        approve(dept, first.id());
        approve(dept, overlap.id());
        approve(venue, first.id());
        blocked(HttpStatus.CONFLICT, () -> approve(venue, overlap.id()));
        assertThat(flow.list(applicant))
                .filteredOn(r -> r.id().equals(overlap.id()))
                .extracting(ApplicationWorkflow.View::status)
                .containsExactly("VENUE_PENDING");
        flow.decide(venue, overlap.id(), new ApplicationWorkflow.Decision("REJECT", "场地已安排"));
        var adjacent = submit(13, 14);
        approve(dept, adjacent.id());
        assertThat(approve(venue, adjacent.id()).status()).isEqualTo("APPROVED");
    }

    @Test
    void finalReviewAndTimeoutAtTheDeadlineProduceOneTerminalRecord() throws Exception {
        var request = submit(12, 14);
        approve(dept, request.id());
        clock.instant.set(request.deadline());
        var barrier = new CyclicBarrier(2);
        try (var executor = Executors.newFixedThreadPool(2)) {
            var decision =
                    executor.submit(
                            () -> {
                                barrier.await(8, TimeUnit.SECONDS);
                                try {
                                    return approve(venue, request.id()).status();
                                } catch (ResponseStatusException e) {
                                    if (e.getStatusCode() != HttpStatus.CONFLICT) throw e;
                                    return "STALE";
                                }
                            });
            var timer =
                    executor.submit(
                            () -> {
                                barrier.await(8, TimeUnit.SECONDS);
                                flow.expire(request.id());
                                return true;
                            });
            assertThat(decision.get(12, TimeUnit.SECONDS)).isIn("EXPIRED", "STALE");
            assertThat(timer.get(12, TimeUnit.SECONDS)).isTrue();
        }
        assertThat(flow.list(applicant).getFirst().status()).isEqualTo("EXPIRED");
        assertThat(
                        db.queryForObject(
                                "SELECT count(*) FROM room_application_step WHERE application_id=?"
                                        + " AND action IN ('APPROVED','EXPIRED')",
                                Integer.class,
                                request.id()))
                .isOne();
        assertThat(book(12, 14)).isEqualTo(201);
    }

    @Test
    void durableFinalApprovalReplaysTheSeatReceiptAfterDeadlineWithoutDuplicatingTheDecision() {
        var application = submit(12, 13);
        approve(dept, application.id());
        UUID attempt = persistInterruptedApproval(application.id());
        Instant start = DAY.atStartOfDay(ApplicationWorkflow.ZONE).plusHours(12).toInstant();
        allocations.occupy(room, application.id(), start, start.plusSeconds(3600), "CS",
                application.reference(), application.deadline(), attempt);

        // Model a process restart after M1 commits, before the acknowledgement reaches M2.
        clock.instant.set(application.deadline().plusSeconds(1));
        flow.expire(application.id());
        assertThat(flow.overdue(clock.instant())).doesNotContain(application.id());
        assertThat(flow.list(applicant).getFirst().status()).isEqualTo("FINALIZING");
        flow.recoverAllocation(application.id());
        flow.recoverAllocation(application.id());
        var done = flow.list(applicant).getFirst();
        assertThat(done.status()).isEqualTo("APPROVED");
        assertThat(done.steps()).extracting(ApplicationWorkflow.Step::action)
                .containsExactly("SUBMITTED", "DEPT_APPROVED", "APPROVED");
        assertThat(done.steps().getLast().actor()).isEqualTo(venue);
    }

    @Test
    void anUndeliveredFinalApprovalAfterDeadlineExpiresAndKeepsTheRoomFree() {
        var application = submit(12, 13);
        approve(dept, application.id());
        persistInterruptedApproval(application.id());
        clock.instant.set(application.deadline().plusSeconds(1));
        blocked(HttpStatus.CONFLICT, () -> flow.recoverAllocation(application.id()));
        assertThat(flow.list(applicant).getFirst().status()).isEqualTo("EXPIRED");
        assertThat(db.queryForObject("SELECT count(*) FROM seat_room_hold WHERE application_id=?",
                Integer.class, application.id())).isZero();
    }

    private UUID persistInterruptedApproval(UUID id) {
        UUID attempt = UUID.randomUUID();
        db.update("""
                UPDATE room_application SET allocation_attempt=?,allocation_actor=?,allocation_reason='使用审批',
                    allocation_department='CS', allocation_retry_at=CURRENT_TIMESTAMP WHERE id=?
                """, attempt, venue, id);
        return attempt;
    }

    @Test
    void concurrentPersonalAndFinalRoomReservationHaveOnlyOneWinner() throws Exception {
        var request = submit(11, 12);
        approve(dept, request.id());
        var barrier = new CyclicBarrier(2);
        try (var executor = Executors.newFixedThreadPool(2)) {
            var single =
                    executor.submit(
                            () -> {
                                barrier.await(8, TimeUnit.SECONDS);
                                return book(11, 12);
                            });
            var whole =
                    executor.submit(
                            () -> {
                                barrier.await(8, TimeUnit.SECONDS);
                                try {
                                    approve(venue, request.id());
                                    return 201;
                                } catch (ResponseStatusException e) {
                                    return e.getStatusCode().value();
                                }
                            });
            assertThat(Set.of(single.get(12, TimeUnit.SECONDS), whole.get(12, TimeUnit.SECONDS)))
                    .containsExactlyInAnyOrder(201, 409);
        }
        String status = flow.list(applicant).getFirst().status();
        int personal =
                db.queryForObject(
                        "SELECT count(*) FROM seat_reservation WHERE seat_id=?",
                        Integer.class,
                        room + "-1");
        assertThat(status).isEqualTo(personal == 1 ? "VENUE_PENDING" : "APPROVED");
    }
}
