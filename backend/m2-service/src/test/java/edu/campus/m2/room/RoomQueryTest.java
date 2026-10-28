package edu.campus.m2.room;

import com.fasterxml.jackson.databind.ObjectMapper;
import edu.campus.common.ApiResponse;
import edu.campus.m2.security.LocalIdentityService;
import edu.campus.m2.security.M2Authorization;
import java.time.*;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.*;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.ApplicationContext;
import org.springframework.context.annotation.*;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.dao.DataAccessException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.ResultActions;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.bind.annotation.*;
import static org.hamcrest.Matchers.*;
import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
@Import(RoomQueryTest.Fixtures.class)
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class RoomQueryTest {
    private static final String PASSWORD = "room-test-only-password";
    private static final String START = "2026-11-02T09:00:00+08:00";
    private static final String END = "2026-11-02T11:00:00+08:00";
    @Autowired MockMvc mvc;
    @Autowired ObjectMapper json;
    @Autowired JdbcTemplate jdbc;
    @Autowired PasswordEncoder passwords;
    @Autowired LocalIdentityService identities;
    @Autowired MutableClock clock;
    @Autowired ApplicationContext context;
    @Autowired PlatformTransactionManager transactions;
    private String hash;

    @BeforeAll void hashPassword() { hash = passwords.encode(PASSWORD); }
    @BeforeEach void reset() {
        clock.now = Instant.parse("2026-11-01T00:00:00Z");
        for (String table : List.of("m2_room_opening_window", "m2_room", "m2_local_session", "m2_local_permission",
                "m2_local_approval_scope", "m2_local_user")) jdbc.update("DELETE FROM " + table);
        user("applicant", "dept-a", List.of(M2Authorization.APPLY), List.of());
        user("reviewer", "dept-a", List.of(M2Authorization.REVIEW), List.of("dept-b"));
        user("review-applicant", "dept-a", List.of(M2Authorization.APPLY, M2Authorization.REVIEW), List.of("dept-b"));
        user("viewer", "dept-a", List.of(), List.of());
        user("outsider", "dept-c", List.of(M2Authorization.APPLY), List.of());
        user("fake-scope", "dept-c", List.of(M2Authorization.APPLY), List.of("dept-b"));
        room("campus", "A", "101", 40, "dept-b", "CAMPUS", true);
        room("own", "A", "201", 24, "dept-a", "DEPARTMENT", true);
        room("foreign", "B", "301", 60, "dept-b", "DEPARTMENT", true);
        room("disabled", "A", "401", 80, "dept-a", "CAMPUS", false);
        room("no-hours", "C", "501", 40, "dept-a", "CAMPUS", true);
        for (int day = 1; day <= 7; day++) {
            window("campus", day, 480, 1320);
            window("foreign", day, 480, 1320);
            window("disabled", day, 480, 1320);
        }
        window("own", 1, 480, 720);
        window("own", 1, 780, 1080);
    }

    private void user(String id, String dept, List<String> grants, List<String> scopes) {
        jdbc.update("INSERT INTO m2_local_user VALUES (?, ?, ?, ?, ?, TRUE)", id, id, hash, id, dept);
        for (String grant : grants) jdbc.update("INSERT INTO m2_local_permission VALUES (?, ?)", id, grant);
        for (String scope : scopes) jdbc.update("INSERT INTO m2_local_approval_scope VALUES (?, ?)", id, scope);
    }
    private void room(String id, String building, String number, int capacity, String dept, String scope, boolean enabled) {
        jdbc.update("INSERT INTO m2_room VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", id, id, building, building, number, capacity, dept, scope, enabled);
    }
    private void window(String room, int day, int start, int end) {
        jdbc.update("INSERT INTO m2_room_opening_window VALUES (?, ?, ?, ?)", room, day, start, end);
    }
    private String bearer(String user) { return "Bearer " + identities.login(user, PASSWORD).token(); }
    private ResultActions check(String room, String start, String end, int count) throws Exception {
        return checkAs("applicant", room, start, end, count);
    }
    private ResultActions checkAs(String user, String room, String start, String end, int count) throws Exception {
        return mvc.perform(post("/api/m2/rooms/" + room + "/check-application")
                .header("Authorization", bearer(user)).contentType("application/json")
                .content(json.writeValueAsString(Map.of("startTime", start, "endTime", end, "attendeeCount", count))));
    }

    @Test void roomListAppliesScopeBeforePaginationAndHasStableOrder() throws Exception {
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant")).param("size", "2"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.total").value(3))
                .andExpect(jsonPath("$.data.items[*].id", contains("campus", "own")));
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant")).param("page", "2").param("size", "2"))
                .andExpect(jsonPath("$.data.items[*].id", contains("no-hours")));
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant")).param("page", "5"))
                .andExpect(jsonPath("$.data.items", hasSize(0))).andExpect(jsonPath("$.data.total").value(3));
    }

    @Test void listFiltersAndDisabledFlagDoNotLeakForeignRooms() throws Exception {
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant"))
                        .param("buildingCode", "A").param("minCapacity", "40").param("includeDisabled", "true"))
                .andExpect(jsonPath("$.data.items[*].id", contains("campus", "disabled")))
                .andExpect(jsonPath("$.data.total").value(2));
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant"))
                        .param("buildingCode", "B").param("departmentId", "dept-b"))
                .andExpect(jsonPath("$.data.total").value(0));
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("applicant"))
                        .param("buildingCode", "A' OR '1'='1"))
                .andExpect(jsonPath("$.data.total").value(0));
    }

    @Test void detailsContainWeeklyWindowsAndDisabledStatus() throws Exception {
        mvc.perform(get("/api/m2/rooms/own").header("Authorization", bearer("applicant")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.room.capacity").value(24))
                .andExpect(jsonPath("$.data.openingWindows", hasSize(2)))
                .andExpect(jsonPath("$.data.openingWindows[0].dayOfWeek").value(1))
                .andExpect(jsonPath("$.data.openingWindows[0].startMinute").value(480));
        mvc.perform(get("/api/m2/rooms/disabled").header("Authorization", bearer("applicant")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.room.enabled").value(false));
    }

    @Test void reviewerScopeExpandsReadingButNotDepartmentApplicationRights() throws Exception {
        mvc.perform(get("/api/m2/rooms/foreign").header("Authorization", bearer("reviewer")))
                .andExpect(status().isOk());
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("reviewer")))
                .andExpect(jsonPath("$.data.total").value(4));
        checkAs("review-applicant", "foreign", START, END, 10).andExpect(status().isForbidden());
        checkAs("reviewer", "campus", START, END, 10).andExpect(status().isForbidden());
        mvc.perform(get("/api/m2/rooms/foreign").header("Authorization", bearer("fake-scope")))
                .andExpect(status().isNotFound());
    }

    @Test void scopeRevocationImmediatelyAffectsRoomVisibility() throws Exception {
        String token = bearer("reviewer");
        mvc.perform(get("/api/m2/rooms/foreign").header("Authorization", token)).andExpect(status().isOk());
        jdbc.update("DELETE FROM m2_local_approval_scope WHERE user_id = 'reviewer'");
        mvc.perform(get("/api/m2/rooms/foreign").header("Authorization", token)).andExpect(status().isNotFound());
    }

    @Test void allNewRoutesRequireAuthenticationAndViewerCannotCheckApplications() throws Exception {
        for (String path : List.of("/api/m2/rooms", "/api/m2/rooms/campus", "/api/m2/application-options")) {
            mvc.perform(get(path)).andExpect(status().isUnauthorized());
        }
        mvc.perform(post("/api/m2/rooms/campus/check-application").contentType("application/json").content("{}"))
                .andExpect(status().isUnauthorized());
        checkAs("viewer", "campus", START, END, 10).andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value("FORBIDDEN"));
        mvc.perform(get("/api/m2/rooms").header("Authorization", bearer("viewer"))).andExpect(status().isOk());
    }

    @Test void invalidListParametersReturn400Envelope() throws Exception {
        for (String query : List.of("page=0", "page=-1", "page=x", "size=0", "size=101", "size=2.5",
                "minCapacity=0", "minCapacity=10001", "includeDisabled=wrong")) {
            mvc.perform(get("/api/m2/rooms?" + query).header("Authorization", bearer("applicant")))
                    .andExpect(status().isBadRequest()).andExpect(jsonPath("$.code").value("INVALID_ARGUMENT"));
        }
        mvc.perform(get("/api/m2/rooms").param("buildingCode", " ").header("Authorization", bearer("applicant")))
                .andExpect(status().isBadRequest()).andExpect(jsonPath("$.code").value("INVALID_ARGUMENT"));
    }

    @Test void unknownAndOutOfScopeRoomLookTheSame() throws Exception {
        for (String room : List.of("missing", "foreign", "z".repeat(65))) {
            mvc.perform(get("/api/m2/rooms/" + room).header("Authorization", bearer("applicant")))
                    .andExpect(status().isNotFound()).andExpect(jsonPath("$.code").value("ROOM_NOT_FOUND"));
        }
        check("foreign", START, END, 10).andExpect(status().isNotFound());
    }

    @Test void optionsPublishConfiguredRulesAndExplicitLimitsOfChecks() throws Exception {
        mvc.perform(get("/api/m2/application-options").header("Authorization", bearer("applicant")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.timeZone").value("Asia/Shanghai"))
                .andExpect(jsonPath("$.data.timeStepMinutes").value(30))
                .andExpect(jsonPath("$.data.minLeadMinutes").value(60))
                .andExpect(jsonPath("$.data.maxDurationMinutes").value(480))
                .andExpect(jsonPath("$.data.maxAdvanceDays").value(30))
                .andExpect(jsonPath("$.data.checksM2ReservationConflicts").value(false))
                .andExpect(jsonPath("$.data.checksOtherModules").value(false));
        assertThrows(IllegalArgumentException.class, () -> new RoomApplicationRules(7, 60, 480, 30));
        assertThrows(IllegalArgumentException.class, () -> new RoomApplicationRules(30, -1, 480, 30));
        assertEquals(15, new RoomApplicationRules(15, 0, 120, 7).options().timeStepMinutes());
    }

    @Test void validCheckReturnsTrueWithoutCreatingAnApplication() throws Exception {
        int tablesBefore = jdbc.queryForObject("SELECT COUNT(*) FROM m2_room", Integer.class);
        check("campus", START, END, 40).andExpect(status().isOk())
                .andExpect(jsonPath("$.data.eligible").value(true)).andExpect(jsonPath("$.data.violations", hasSize(0)))
                .andExpect(jsonPath("$.data.checkScope").value("LOCAL_ROOM_RULES_ONLY"))
                .andExpect(jsonPath("$.data.notChecked", hasItem("M2_RESERVATION_CONFLICTS")));
        assertEquals(tablesBefore, jdbc.queryForObject("SELECT COUNT(*) FROM m2_room", Integer.class));
    }

    @Test void capacityAndDisabledFailuresAreBusinessResultsNotFakeSuccess() throws Exception {
        check("campus", START, END, 41).andExpect(status().isOk()).andExpect(jsonPath("$.data.eligible").value(false))
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("CAPACITY_EXCEEDED")));
        check("disabled", START, END, 10).andExpect(status().isOk()).andExpect(jsonPath("$.data.eligible").value(false))
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("ROOM_DISABLED")));
    }

    @Test void closedWeekdayGapsAndMissingScheduleAreRejected() throws Exception {
        check("own", "2026-11-03T09:00:00+08:00", "2026-11-03T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("OUTSIDE_OPENING_HOURS")));
        check("own", "2026-11-02T11:30:00+08:00", "2026-11-02T13:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(false))
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("OUTSIDE_OPENING_HOURS")));
        check("no-hours", START, END, 10).andExpect(jsonPath("$.data.eligible").value(false));
    }

    @Test void adjacentAndOverlappingOpeningWindowsCoverTheWholeInterval() throws Exception {
        window("own", 1, 720, 780);
        window("own", 1, 690, 800);
        check("own", "2026-11-02T11:30:00+08:00", "2026-11-02T13:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
    }

    @Test void openingBoundariesAreExactAndEndIsExclusive() throws Exception {
        check("campus", "2026-11-02T08:00:00+08:00", "2026-11-02T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-11-02T20:00:00+08:00", "2026-11-02T22:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-11-02T07:30:00+08:00", "2026-11-02T08:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("OUTSIDE_OPENING_HOURS")));
        check("campus", "2026-11-02T21:00:00+08:00", "2026-11-02T22:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(false));
    }

    @Test void invalidBodiesAndIntervalsReturn400IncludingFractionalAttendees() throws Exception {
        for (String body : List.of("{}", "null", "{", json.writeValueAsString(Map.of("startTime", "2026-11-02T09:00:00", "endTime", END, "attendeeCount", 10)),
                json.writeValueAsString(Map.of("startTime", START, "endTime", END, "attendeeCount", 1.5)))) {
            mvc.perform(post("/api/m2/rooms/campus/check-application").header("Authorization", bearer("applicant"))
                            .contentType("application/json").content(body))
                    .andExpect(status().isBadRequest()).andExpect(jsonPath("$.code").value("INVALID_ARGUMENT"));
        }
        for (int count : List.of(0, -1, 10001)) check("campus", START, END, count).andExpect(status().isBadRequest());
        check("campus", END, START, 10).andExpect(status().isBadRequest());
        check("campus", START, START, 10).andExpect(status().isBadRequest());
    }

    @Test void minLeadBoundaryAndPastStartAreEvaluatedUsingServerClock() throws Exception {
        check("campus", "2026-11-01T09:00:00+08:00", "2026-11-01T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-11-01T08:30:00+08:00", "2026-11-01T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("INSUFFICIENT_LEAD_TIME")));
        check("campus", "2026-11-01T08:00:00+08:00", "2026-11-01T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("START_IN_PAST")));
    }

    @Test void advanceWindowUsesShanghaiDatesAndIsInclusive() throws Exception {
        check("campus", "2026-12-01T21:00:00+08:00", "2026-12-01T22:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-12-02T09:00:00+08:00", "2026-12-02T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("ADVANCE_WINDOW_EXCEEDED")));
        clock.now = Instant.parse("2026-11-01T18:00:00Z"); // already November 2 in Shanghai
        check("campus", "2026-12-02T09:00:00+08:00", "2026-12-02T10:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
    }

    @Test void durationAndTimeStepBoundariesAreCheckedIncludingSecondsAndNanos() throws Exception {
        check("campus", "2026-11-02T08:00:00+08:00", "2026-11-02T16:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-11-02T08:00:00+08:00", "2026-11-02T16:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("DURATION_EXCEEDED")));
        for (String start : List.of("2026-11-02T09:15:00+08:00", "2026-11-02T09:00:01+08:00", "2026-11-02T09:00:00.001+08:00")) {
            check("campus", start, END, 10).andExpect(jsonPath("$.data.violations[*].code", hasItem("TIME_STEP_MISMATCH")));
        }
    }

    @Test void equivalentOffsetTimesAreNormalizedBeforeChecking() throws Exception {
        check("campus", "2026-11-02T01:00:00Z", "2026-11-02T03:00:00Z", 10)
                .andExpect(jsonPath("$.data.eligible").value(true))
                .andExpect(jsonPath("$.data.startTime").value("2026-11-02T09:00:00+08:00"));
        check("campus", "2026-11-02T10:00:00+09:00", "2026-11-02T12:00:00+09:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
    }

    @Test void midnightEndBelongsToStartingDayButLaterEndCrossesDay() throws Exception {
        window("campus", 1, 1320, 1440);
        check("campus", "2026-11-02T22:00:00+08:00", "2026-11-03T00:00:00+08:00", 10)
                .andExpect(jsonPath("$.data.eligible").value(true));
        check("campus", "2026-11-02T22:00:00+08:00", "2026-11-03T00:30:00+08:00", 10)
                .andExpect(jsonPath("$.data.violations[*].code", hasItem("CROSS_DAY_NOT_SUPPORTED")));
    }

    @Test void developmentSeedIsIdempotentAndPreservesExistingRoomChanges() {
        assertFalse(context.containsBean("localRoomSeeder"));
        LocalRoomSeeder seeder = new LocalRoomSeeder(jdbc);
        TransactionTemplate tx = new TransactionTemplate(transactions);
        tx.executeWithoutResult(status -> seeder.run(null));
        jdbc.update("UPDATE m2_room SET capacity = 51, enabled = FALSE WHERE id = 'm2-room-campus-101'");
        jdbc.update("DELETE FROM m2_room_opening_window WHERE room_id = 'm2-room-campus-101' AND day_of_week = 1");
        tx.executeWithoutResult(status -> seeder.run(null));
        assertEquals(8, jdbc.queryForObject("SELECT COUNT(*) FROM m2_room", Integer.class));
        assertEquals(51, jdbc.queryForObject("SELECT capacity FROM m2_room WHERE id = 'm2-room-campus-101'", Integer.class));
        assertEquals(0, jdbc.queryForObject("SELECT COUNT(*) FROM m2_room_opening_window WHERE room_id = 'm2-room-campus-101' AND day_of_week = 1", Integer.class));
    }

    @Test void databaseConstraintsRejectInvalidRoomAndOpeningData() {
        assertCheckViolation(() -> room("bad", "Z", "1", 0, "dept-a", "CAMPUS", true));
        assertThrows(DataIntegrityViolationException.class, () -> room("duplicate", "A", "101", 10, "dept-a", "CAMPUS", true));
        assertCheckViolation(() -> window("campus", 8, 480, 600));
        assertCheckViolation(() -> window("campus", 1, 1400, 1300));
        assertThrows(DataIntegrityViolationException.class, () -> window("nonexistent", 1, 480, 600));
    }

    private void assertCheckViolation(org.junit.jupiter.api.function.Executable statement) {
        DataAccessException failure = assertThrows(DataAccessException.class, statement);
        java.sql.SQLException sql = assertInstanceOf(java.sql.SQLException.class, failure.getCause());
        // MySQL's CHECK failure has SQLState HY000 and vendor code 3819; H2 uses 23513.
        assertTrue(sql.getErrorCode() == 3819 || "23513".equals(sql.getSQLState()), sql.getSQLState());
    }

    @Test void submissionValidationEntryRejectsBadConditionsWith409() throws Exception {
        String body = json.writeValueAsString(Map.of("startTime", START, "endTime", END, "attendeeCount", 10));
        mvc.perform(post("/api/m2/_test/require-room/disabled").header("Authorization", bearer("applicant"))
                        .contentType("application/json").content(body))
                .andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("ROOM_DISABLED"));
        mvc.perform(post("/api/m2/_test/require-room/campus").header("Authorization", bearer("applicant"))
                        .contentType("application/json").content(body))
                .andExpect(status().isOk());
    }

    static class MutableClock extends Clock {
        Instant now = Instant.parse("2026-11-01T00:00:00Z");
        @Override public ZoneId getZone() { return ZoneOffset.UTC; }
        @Override public Clock withZone(ZoneId zone) { return Clock.fixed(now, zone); }
        @Override public Instant instant() { return now; }
    }
    @TestConfiguration static class Fixtures {
        @Bean @Primary MutableClock roomClock() { return new MutableClock(); }
        @Bean GuardProbe guardProbe(RoomService rooms) { return new GuardProbe(rooms); }
    }
    @RestController static class GuardProbe {
        private final RoomService rooms;
        GuardProbe(RoomService rooms) { this.rooms = rooms; }
        @PostMapping("/api/m2/_test/require-room/{id}") ApiResponse<RoomService.CheckResult> validate(
                @PathVariable String id, @RequestBody RoomService.CheckRequest request) {
            return ApiResponse.ok(rooms.requireEligible(id, request));
        }
    }
}
