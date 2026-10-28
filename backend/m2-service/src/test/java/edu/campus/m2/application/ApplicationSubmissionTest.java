package edu.campus.m2.application;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.JsonNode;
import edu.campus.m2.security.LocalIdentityService;
import edu.campus.m2.security.M2Authorization;
import jakarta.servlet.ServletException;
import java.time.*;
import java.util.*;
import java.util.concurrent.*;
import org.junit.jupiter.api.*;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.ApplicationContext;
import org.springframework.context.annotation.*;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.ResultActions;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import static org.hamcrest.Matchers.*;
import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
@Import(ApplicationSubmissionTest.Fixtures.class)
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class ApplicationSubmissionTest {
    private static final String PASSWORD = "application-test-only-password";
    @Autowired MockMvc mvc;
    @Autowired ObjectMapper json;
    @Autowired JdbcTemplate jdbc;
    @Autowired PasswordEncoder passwords;
    @Autowired LocalIdentityService identities;
    @Autowired MutableClock clock;
    @Autowired PlatformTransactionManager transactions;
    @Autowired ApplicationContext context;
    private String passwordHash;

    @BeforeAll void hashPassword() { passwordHash = passwords.encode(PASSWORD); }
    @BeforeEach void reset() {
        clock.now = Instant.parse("2026-11-01T00:00:00Z");
        for (String table : List.of("m2_application_stage", "m2_application", "m2_approval_route", "m2_approval_policy_step",
                "m2_approval_policy", "m2_room_opening_window", "m2_room", "m2_local_session", "m2_local_permission",
                "m2_local_approval_scope", "m2_local_user")) jdbc.update("DELETE FROM " + table);
        user("applicant", M2Authorization.APPLY);
        user("other", M2Authorization.APPLY);
        user("viewer", null);
        user("reviewer-a", M2Authorization.REVIEW);
        user("reviewer-b", M2Authorization.REVIEW);
        jdbc.update("INSERT INTO m2_room VALUES ('campus','示例教室','A','教学楼A','101',40,'dept-a','CAMPUS',TRUE)");
        for (int day = 1; day <= 7; day++) jdbc.update("INSERT INTO m2_room_opening_window VALUES ('campus',?,480,1320)", day);
        jdbc.update("INSERT INTO m2_approval_policy VALUES ('policy-v1','dept-a',1,'两级审批',TRUE,1440,30)");
        jdbc.update("INSERT INTO m2_approval_policy_step VALUES ('policy-v1',1,'初审','reviewer-a',720)");
        jdbc.update("INSERT INTO m2_approval_policy_step VALUES ('policy-v1',2,'终审','reviewer-b',720)");
        jdbc.update("INSERT INTO m2_approval_route VALUES ('dept-a','policy-v1')");
    }
    private void user(String id, String permission) {
        jdbc.update("INSERT INTO m2_local_user VALUES (?,?,?,?,?,TRUE)", id, id, passwordHash, id, "dept-a");
        if (permission != null) jdbc.update("INSERT INTO m2_local_permission VALUES (?,?)", id, permission);
        if (M2Authorization.REVIEW.equals(permission)) jdbc.update("INSERT INTO m2_local_approval_scope VALUES (?,'dept-a')", id);
    }
    private String bearer(String user) { return "Bearer " + identities.login(user, PASSWORD).token(); }
    private Map<String,Object> request() {
        return new HashMap<>(Map.of("roomId", "campus", "startTime", "2026-11-02T09:00:00+08:00",
                "endTime", "2026-11-02T11:00:00+08:00", "attendeeCount", 20, "purpose", "软件工程项目讨论"));
    }
    private ResultActions submit(String key, Map<String,Object> body) throws Exception {
        return submitAs("applicant", key, body);
    }
    private ResultActions submitAs(String user, String key, Map<String,Object> body) throws Exception {
        return mvc.perform(post("/api/m2/applications").header("Authorization", bearer(user))
                .header("Idempotency-Key", key).contentType("application/json").content(json.writeValueAsString(body)));
    }
    private int count(String table) { return jdbc.queryForObject("SELECT COUNT(*) FROM " + table, Integer.class); }

    @Test void previewShowsOrderedMultiLevelPolicy() throws Exception {
        mvc.perform(get("/api/m2/rooms/campus/approval-flow").header("Authorization", bearer("applicant")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.version").value(1))
                .andExpect(jsonPath("$.data.steps[*].stepNumber", contains(1,2)))
                .andExpect(jsonPath("$.data.steps[*].approverId", contains("reviewer-a","reviewer-b")));
    }
    @Test void requiresAuthenticationAndApplicationPermission() throws Exception {
        mvc.perform(get("/api/m2/rooms/campus/approval-flow")).andExpect(status().isUnauthorized());
        mvc.perform(post("/api/m2/applications").contentType("application/json").content("{}"))
                .andExpect(status().isUnauthorized());
        submitAs("viewer", "key", request()).andExpect(status().isForbidden());
        mvc.perform(get("/api/m2/rooms/campus/approval-flow").header("Authorization", bearer("viewer")))
                .andExpect(status().isForbidden());
        assertEquals(0, count("m2_application"));
    }
    @Test void creationPersistsApplicationAndAllStageSnapshots() throws Exception {
        String body = submit("new", request()).andExpect(status().isCreated())
                .andExpect(header().string("Idempotency-Replayed", "false"))
                .andExpect(jsonPath("$.data.applicationId", startsWith("m2-app-")))
                .andExpect(jsonPath("$.data.status").value("PENDING_APPROVAL"))
                .andExpect(jsonPath("$.data.currentStep").value(1))
                .andExpect(jsonPath("$.data.openingWindows", hasSize(7)))
                .andExpect(jsonPath("$.data.policy.version").value(1))
                .andExpect(jsonPath("$.data.stages[*].status", contains("PENDING","WAITING")))
                .andExpect(jsonPath("$.data.stages[1].deadline").isEmpty())
                .andReturn().getResponse().getContentAsString();
        assertEquals(1, count("m2_application"));
        assertEquals(2, count("m2_application_stage"));
        JsonNode data = json.readTree(body).path("data");
        assertEquals("applicant", data.path("applicantId").asText());
        assertEquals(Instant.parse("2026-11-02T01:00:00Z"), Instant.parse(data.path("startTime").asText()));
        assertEquals(LocalDateTime.parse("2026-11-02T01:00:00"), jdbc.queryForObject(
                "SELECT start_time_utc FROM m2_application", LocalDateTime.class));
        assertEquals("PENDING", jdbc.queryForObject("SELECT status FROM m2_application_stage WHERE step_number=1", String.class));
        assertEquals("WAITING", jdbc.queryForObject("SELECT status FROM m2_application_stage WHERE step_number=2", String.class));
    }
    @Test void ignoresClientIdentityAndStatusClaims() throws Exception {
        var body = request();
        body.put("applicantId", "other"); body.put("status", "APPROVED"); body.put("currentStep", 2);
        submit("claims", body).andExpect(status().isCreated())
                .andExpect(jsonPath("$.data.applicantId").value("applicant"))
                .andExpect(jsonPath("$.data.status").value("PENDING_APPROVAL"))
                .andExpect(jsonPath("$.data.currentStep").value(1));
    }
    @Test void validatesIdempotencyHeaderAndBody() throws Exception {
        String token = bearer("applicant");
        mvc.perform(post("/api/m2/applications").header("Authorization", token).contentType("application/json")
                .content(json.writeValueAsString(request()))).andExpect(status().isBadRequest());
        for (String key : List.of(" ", "bad/key", "x".repeat(129))) submit(key, request()).andExpect(status().isBadRequest());
        for (String field : List.of("roomId","startTime","endTime","attendeeCount","purpose")) {
            var body = request(); body.remove(field); submit("missing-" + field, body).andExpect(status().isBadRequest());
        }
        assertEquals(0, count("m2_application"));
    }
    @Test void validatesPurposeAndIntegerAttendees() throws Exception {
        for (Object purpose : List.of(" ", "字".repeat(1001))) {
            var body = request(); body.put("purpose", purpose); submit("bad-purpose", body).andExpect(status().isBadRequest());
        }
        var fractional = request(); fractional.put("attendeeCount", 1.5);
        submit("fractional", fractional).andExpect(status().isBadRequest());
        var good = request(); good.put("purpose", "  项目讨论  ");
        submit("trimmed", good).andExpect(status().isCreated()).andExpect(jsonPath("$.data.purpose").value("项目讨论"));
    }
    @Test void rechecksRoomConditionsAtSubmission() throws Exception {
        var large = request(); large.put("attendeeCount", 41);
        submit("capacity", large).andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("CAPACITY_EXCEEDED"));
        jdbc.update("UPDATE m2_room SET enabled=FALSE");
        submit("disabled", request()).andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("ROOM_DISABLED"));
        assertEquals(0, count("m2_application")); assertEquals(0, count("m2_application_stage"));
    }
    @Test void invalidAndHiddenRoomsDoNotCreateApplications() throws Exception {
        var absent = request(); absent.put("roomId", "missing"); submit("missing", absent).andExpect(status().isNotFound());
        jdbc.update("UPDATE m2_room SET access_scope='DEPARTMENT', department_id='dept-other'");
        submit("hidden", request()).andExpect(status().isNotFound());
        assertEquals(0, count("m2_application"));
    }
    @Test void missingOrDisabledPolicyIsNotAutoApproved() throws Exception {
        jdbc.update("DELETE FROM m2_approval_route");
        submit("missing-policy", request()).andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value("APPROVAL_POLICY_NOT_CONFIGURED"));
        jdbc.update("INSERT INTO m2_approval_route VALUES ('dept-a','policy-v1')");
        jdbc.update("UPDATE m2_approval_policy SET enabled=FALSE");
        submit("disabled-policy", request()).andExpect(status().isConflict());
        assertEquals(0, count("m2_application"));
    }
    @Test void rejectsEmptyOrNoncontiguousWorkflow() throws Exception {
        jdbc.update("DELETE FROM m2_approval_policy_step WHERE step_number=1");
        submit("gap", request()).andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("APPROVAL_POLICY_INVALID"));
        jdbc.update("DELETE FROM m2_approval_policy_step");
        submit("empty", request()).andExpect(status().isConflict());
        assertEquals(0, count("m2_application"));
    }
    @Test void unavailableOrUnqualifiedApproversRejectTheWholeSubmission() throws Exception {
        jdbc.update("UPDATE m2_local_user SET enabled=FALSE WHERE id='reviewer-b'");
        submit("disabled-reviewer", request()).andExpect(status().isConflict());
        jdbc.update("UPDATE m2_local_user SET enabled=TRUE WHERE id='reviewer-b'");
        jdbc.update("DELETE FROM m2_local_permission WHERE user_id='reviewer-b'");
        submit("no-review", request()).andExpect(status().isConflict());
        jdbc.update("INSERT INTO m2_local_permission VALUES ('reviewer-b',?)", M2Authorization.REVIEW);
        jdbc.update("DELETE FROM m2_local_approval_scope WHERE user_id='reviewer-b'");
        submit("wrong-scope", request()).andExpect(status().isConflict());
        assertEquals(0, count("m2_application"));
    }
    @Test void doesNotAssignApplicantAsTheirOwnApprover() throws Exception {
        jdbc.update("INSERT INTO m2_local_permission VALUES ('reviewer-a',?)", M2Authorization.APPLY);
        submitAs("reviewer-a", "self", request()).andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value("APPROVAL_POLICY_INVALID"));
    }
    @Test void computesOverallAndCurrentStageDeadlinesBeforeStart() throws Exception {
        var body = request(); body.put("startTime", "2026-11-01T09:00:00+08:00"); body.put("endTime", "2026-11-01T10:00:00+08:00");
        submit("deadline", body).andExpect(status().isCreated())
                .andExpect(jsonPath("$.data.approvalDeadline").value("2026-11-01T00:30:00Z"))
                .andExpect(jsonPath("$.data.stages[0].deadline").value("2026-11-01T00:30:00Z"));
        jdbc.update("UPDATE m2_approval_policy SET approval_cutoff_minutes=60");
        submit("no-window", body).andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("NO_APPROVAL_WINDOW"));
        assertEquals(1, count("m2_application"));
    }
    @Test void sameKeyReturnsIdenticalOriginalReceiptEvenAfterRulesChange() throws Exception {
        String first = submit("retry", request()).andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        jdbc.update("UPDATE m2_room SET enabled=FALSE, name='变更后的教室'");
        jdbc.update("DELETE FROM m2_room_opening_window");
        jdbc.update("UPDATE m2_approval_policy SET name='新流程标题', enabled=FALSE");
        jdbc.update("UPDATE m2_local_user SET display_name='改名审批人' WHERE id='reviewer-a'");
        clock.now = Instant.parse("2026-11-03T00:00:00Z");
        String replay = submit("retry", request()).andExpect(status().isOk())
                .andExpect(header().string("Idempotency-Replayed", "true")).andReturn().getResponse().getContentAsString();
        assertEquals(first, replay);
        assertEquals(1, count("m2_application")); assertEquals(2, count("m2_application_stage"));
    }
    @Test void newPolicyVersionOnlyChangesNewApplications() throws Exception {
        String original = submit("old-policy", request()).andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        user("reviewer-c", M2Authorization.REVIEW);
        jdbc.update("INSERT INTO m2_approval_policy VALUES ('policy-v2','dept-a',2,'三级新流程',TRUE,1440,30)");
        jdbc.update("INSERT INTO m2_approval_policy_step VALUES ('policy-v2',1,'新初审','reviewer-a',720)");
        jdbc.update("INSERT INTO m2_approval_policy_step VALUES ('policy-v2',2,'新复审','reviewer-b',720)");
        jdbc.update("INSERT INTO m2_approval_policy_step VALUES ('policy-v2',3,'新终审','reviewer-c',720)");
        jdbc.update("UPDATE m2_approval_route SET policy_id='policy-v2'");
        submit("new-policy", request()).andExpect(status().isCreated())
                .andExpect(jsonPath("$.data.policy.version").value(2)).andExpect(jsonPath("$.data.stages", hasSize(3)));
        assertEquals(original, submit("old-policy", request()).andExpect(status().isOk()).andReturn().getResponse().getContentAsString());
        assertEquals(5, count("m2_application_stage"));
    }
    @Test void differentPayloadCannotReuseTheKey() throws Exception {
        submit("reuse", request()).andExpect(status().isCreated());
        var changed = request(); changed.put("purpose", "其他用途");
        submit("reuse", changed).andExpect(status().isConflict()).andExpect(jsonPath("$.code").value("IDEMPOTENCY_KEY_REUSED"));
        assertEquals(1, count("m2_application"));
    }
    @Test void equivalentOffsetAndTrimmedPurposeHaveSameCanonicalRequest() throws Exception {
        String first = submit("canonical", request()).andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        var body = request(); body.put("startTime", "2026-11-02T01:00:00Z"); body.put("endTime", "2026-11-02T03:00:00Z");
        body.put("purpose", "  软件工程项目讨论  ");
        assertEquals(first, submit("canonical", body).andExpect(status().isOk()).andReturn().getResponse().getContentAsString());
    }
    @Test void keysAreUserScopedAndCaseSensitive() throws Exception {
        submit("CaseKey", request()).andExpect(status().isCreated());
        submit("casekey", request()).andExpect(status().isCreated());
        submitAs("other", "CaseKey", request()).andExpect(status().isCreated()).andExpect(jsonPath("$.data.applicantId").value("other"));
        assertEquals(3, count("m2_application"));
    }
    @Test void anotherKeyCanCreateAnotherPendingApplicationForTheSameTime() throws Exception {
        submit("one", request()).andExpect(status().isCreated());
        submit("two", request()).andExpect(status().isCreated());
        assertEquals(2, count("m2_application")); // Pending requests do not reserve the room.
    }
    @Test void concurrentSameKeyCreatesOnlyOneCompleteApplication() throws Exception {
        String token = bearer("applicant");
        String body = json.writeValueAsString(request());
        CountDownLatch start = new CountDownLatch(1);
        try (ExecutorService pool = Executors.newFixedThreadPool(6)) {
            List<Future<org.springframework.mock.web.MockHttpServletResponse>> futures = new ArrayList<>();
            for (int i = 0; i < 6; i++) futures.add(pool.submit(() -> {
                start.await();
                return mvc.perform(post("/api/m2/applications").header("Authorization", token).header("Idempotency-Key", "concurrent")
                        .contentType("application/json").content(body)).andReturn().getResponse();
            }));
            start.countDown();
            Set<String> ids = new HashSet<>(); int created = 0;
            for (var future : futures) {
                var response = future.get(30, TimeUnit.SECONDS);
                assertTrue(response.getStatus() == 200 || response.getStatus() == 201, "HTTP " + response.getStatus());
                if (response.getStatus() == 201) created++;
                ids.add(json.readTree(response.getContentAsString()).path("data").path("applicationId").asText());
            }
            assertEquals(1, created); assertEquals(1, ids.size());
        }
        assertEquals(1, count("m2_application")); assertEquals(2, count("m2_application_stage"));
    }
    @Test void databaseFailureDuringSecondStageRollsBackAllWritesAndKey() throws Exception {
        boolean mysql;
        try (var connection = jdbc.getDataSource().getConnection()) {
            mysql = connection.getMetaData().getDatabaseProductName().contains("MySQL");
        }
        jdbc.execute("ALTER TABLE m2_application_stage ADD CONSTRAINT test_reject_second_stage CHECK (step_number < 2)");
        try {
            ServletException failure = assertThrows(ServletException.class, () -> submit("rollback", request()));
            assertInstanceOf(org.springframework.dao.DataAccessException.class, failure.getCause());
            assertEquals(0, count("m2_application")); assertEquals(0, count("m2_application_stage"));
        } finally {
            jdbc.execute("ALTER TABLE m2_application_stage DROP " + (mysql ? "CHECK " : "CONSTRAINT ") + "test_reject_second_stage");
        }
        submit("rollback", request()).andExpect(status().isCreated());
        assertEquals(2, count("m2_application_stage"));
    }
    @Test void optInWorkflowSeedIsIdempotentAndDoesNotResetActiveRoute() {
        assertFalse(context.containsBean("localWorkflowSeeder"));
        user("m2-local-approver", M2Authorization.REVIEW);
        MockEnvironment env = new MockEnvironment().withProperty("campus.m2.workflow.final-approver-password", PASSWORD);
        var seeder = new LocalWorkflowSeeder(jdbc, passwords, env);
        var tx = new TransactionTemplate(transactions);
        tx.executeWithoutResult(status -> seeder.run(null));
        jdbc.update("UPDATE m2_approval_policy SET name='人工配置后的名称' WHERE id='m2-policy-software-v1'");
        jdbc.update("INSERT INTO m2_approval_policy VALUES ('software-v2','dept-software',2,'新版示例',TRUE,1440,30)");
        jdbc.update("UPDATE m2_approval_route SET policy_id='software-v2' WHERE department_id='dept-software'");
        tx.executeWithoutResult(status -> seeder.run(null));
        assertEquals(3, count("m2_approval_policy"));
        assertEquals("software-v2", jdbc.queryForObject("SELECT policy_id FROM m2_approval_route WHERE department_id='dept-software'", String.class));
        assertEquals("人工配置后的名称", jdbc.queryForObject("SELECT name FROM m2_approval_policy WHERE id='m2-policy-software-v1'", String.class));
        String hash = jdbc.queryForObject("SELECT password_hash FROM m2_local_user WHERE id='m2-local-final-approver'", String.class);
        assertTrue(passwords.matches(PASSWORD, hash));
        assertNotEquals(PASSWORD, hash);
    }
    @Test void invalidSeedPasswordCreatesNoPartialData() {
        var seeder = new LocalWorkflowSeeder(jdbc, passwords, new MockEnvironment());
        assertThrows(IllegalArgumentException.class, () -> seeder.run(null));
        assertEquals(1, count("m2_approval_policy"));
    }

    static class MutableClock extends Clock {
        Instant now = Instant.parse("2026-11-01T00:00:00Z");
        @Override public ZoneId getZone() { return ZoneOffset.UTC; }
        @Override public Clock withZone(ZoneId zone) { return Clock.fixed(now, zone); }
        @Override public Instant instant() { return now; }
    }
    @TestConfiguration static class Fixtures {
        @Bean @Primary MutableClock submissionClock() { return new MutableClock(); }
    }
}
