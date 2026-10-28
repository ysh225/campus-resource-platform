package edu.campus.m2.security;

import com.fasterxml.jackson.databind.ObjectMapper;
import edu.campus.common.ApiResponse;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.*;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.bind.annotation.*;
import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
@Import(IdentitySecurityTest.Fixtures.class)
@TestInstance(TestInstance.Lifecycle.PER_CLASS)
class IdentitySecurityTest {
    private static final String PASSWORD = "test-only-correct-password";
    @Autowired MockMvc mvc;
    @Autowired ObjectMapper json;
    @Autowired JdbcTemplate jdbc;
    @Autowired PasswordEncoder passwords;
    @Autowired MutableClock clock;
    @Autowired PlatformTransactionManager transactions;
    private String passwordHash;

    @BeforeAll void hashPassword() { passwordHash = passwords.encode(PASSWORD); }

    @BeforeEach void reset() {
        clock.now = Instant.parse("2026-11-01T00:00:00Z");
        jdbc.update("DELETE FROM m2_local_session");
        jdbc.update("DELETE FROM m2_local_permission");
        jdbc.update("DELETE FROM m2_local_approval_scope");
        jdbc.update("DELETE FROM m2_local_user");
        account("applicant", "dept-a", true, List.of(M2Authorization.APPLY), List.of());
        account("other", "dept-a", true, List.of(M2Authorization.APPLY), List.of());
        account("approver", "dept-a", true, List.of(M2Authorization.APPLY, M2Authorization.REVIEW), List.of("dept-a"));
        account("foreign", "dept-b", true, List.of(M2Authorization.REVIEW), List.of("dept-b"));
        account("viewer", "dept-a", true, List.of(), List.of());
        account("no-scope", "dept-a", true, List.of(M2Authorization.REVIEW), List.of());
        account("disabled", "dept-a", false, List.of(M2Authorization.APPLY), List.of());
    }

    private void account(String name, String department, boolean enabled, List<String> grants, List<String> scopes) {
        jdbc.update("INSERT INTO m2_local_user (id, username, password_hash, display_name, department_id, enabled) "
                + "VALUES (?, ?, ?, ?, ?, ?)", name, name, passwordHash, name, department, enabled);
        for (String grant : grants) jdbc.update("INSERT INTO m2_local_permission VALUES (?, ?)", name, grant);
        for (String scope : scopes) jdbc.update("INSERT INTO m2_local_approval_scope VALUES (?, ?)", name, scope);
    }

    private String login(String name) throws Exception {
        String body = mvc.perform(post("/api/m2/auth/login").contentType("application/json")
                        .content(json.writeValueAsString(Map.of("username", name, "password", PASSWORD))))
                .andExpect(status().isOk()).andExpect(header().string("Cache-Control", "no-store"))
                .andExpect(jsonPath("$.data.tokenType").value("Bearer"))
                .andExpect(jsonPath("$.data.expiresIn").value(3600))
                .andReturn().getResponse().getContentAsString();
        return json.readTree(body).path("data").path("token").asText();
    }

    @Test void loginReturnsTrustedIdentityAndNeverPassword() throws Exception {
        String token = login("applicant");
        assertEquals(43, token.length());
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + token)
                        .header("X-User-Id", "approver").param("userId", "approver"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.userId").value("applicant"))
                .andExpect(jsonPath("$.data.departmentId").value("dept-a"))
                .andExpect(jsonPath("$.data.permissions[0]").value(M2Authorization.APPLY))
                .andExpect(jsonPath("$.data.password").doesNotExist())
                .andExpect(jsonPath("$.data.passwordHash").doesNotExist());
    }

    @Test void wrongUnknownAndDisabledCredentialsReturnSame401() throws Exception {
        for (var credentials : List.of(Map.of("username", "applicant", "password", "wrong-password"),
                Map.of("username", "unknown", "password", PASSWORD),
                Map.of("username", "disabled", "password", PASSWORD))) {
            mvc.perform(post("/api/m2/auth/login").contentType("application/json")
                            .content(json.writeValueAsString(credentials)))
                    .andExpect(status().isUnauthorized()).andExpect(jsonPath("$.code").value("UNAUTHORIZED"));
        }
        assertEquals(0, jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_session", Integer.class));
    }

    @Test void malformedCredentialsAndJsonReturn400Envelope() throws Exception {
        for (String body : List.of("{}", "null", "{", "{\"username\":\"a\",\"password\":\"" + "x".repeat(73) + "\"}")) {
            mvc.perform(post("/api/m2/auth/login").contentType("application/json").content(body))
                    .andExpect(status().isBadRequest()).andExpect(jsonPath("$.code").value("INVALID_ARGUMENT"));
        }
    }

    @Test void missingForgedAndMalformedTokensCannotAuthenticate() throws Exception {
        mvc.perform(get("/api/m2/auth/me").header("X-User-Id", "approver").param("userId", "approver"))
                .andExpect(status().isUnauthorized()).andExpect(jsonPath("$.code").value("UNAUTHORIZED"));
        for (String value : List.of("Bearer " + "A".repeat(43), "Bearer bad", "Basic anything", "Bearer ")) {
            mvc.perform(get("/api/m2/auth/me").header("Authorization", value))
                    .andExpect(status().isUnauthorized()).andExpect(jsonPath("$.code").value("UNAUTHORIZED"));
        }
        mvc.perform(get("/api/m2/future-business-route")).andExpect(status().isUnauthorized());
    }

    @Test void expiredTokenDoesNotPreventNewLogin() throws Exception {
        mvc.perform(post("/api/m2/auth/login").header("Authorization", "Bearer expired")
                        .contentType("application/json")
                        .content(json.writeValueAsString(Map.of("username", "applicant", "password", PASSWORD))))
                .andExpect(status().isOk());
    }

    @Test void eligibilityDistinguishesApplicantViewerAndScopedReviewer() throws Exception {
        mvc.perform(get("/api/m2/eligibility").header("Authorization", "Bearer " + login("applicant")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.eligibleToApply").value(true))
                .andExpect(jsonPath("$.data.canApprove").value(false));
        mvc.perform(get("/api/m2/eligibility").header("Authorization", "Bearer " + login("viewer")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.eligibleToApply").value(false))
                .andExpect(jsonPath("$.data.ineligibilityReason").value("MISSING_APPLICATION_PERMISSION"));
        mvc.perform(get("/api/m2/eligibility").header("Authorization", "Bearer " + login("approver")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.canApprove").value(true))
                .andExpect(jsonPath("$.data.approvalDepartmentIds[0]").value("dept-a"));
        mvc.perform(get("/api/m2/eligibility").header("Authorization", "Bearer " + login("no-scope")))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data.canApprove").value(false));
    }

    @Test void serverAuthorizationRejectsViewerAndIgnoresClaimedApplicant() throws Exception {
        mvc.perform(post("/api/m2/_test/apply").header("Authorization", "Bearer " + login("viewer"))
                        .header("X-Role", "ADMIN").param("userId", "approver"))
                .andExpect(status().isForbidden()).andExpect(jsonPath("$.code").value("FORBIDDEN"));
        mvc.perform(post("/api/m2/_test/apply").header("Authorization", "Bearer " + login("applicant"))
                        .param("userId", "other"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.data").value("applicant"));
    }

    @Test void ownDataIsReadableButOtherApplicantsAndForeignReviewersAreDenied() throws Exception {
        mvc.perform(get("/api/m2/_test/record/read").header("Authorization", "Bearer " + login("applicant")))
                .andExpect(status().isOk());
        for (String user : List.of("other", "viewer", "foreign", "no-scope")) {
            mvc.perform(get("/api/m2/_test/record/read").header("Authorization", "Bearer " + login(user)))
                    .andExpect(status().isForbidden());
        }
        mvc.perform(get("/api/m2/_test/record/read").header("Authorization", "Bearer " + login("approver")))
                .andExpect(status().isOk());
    }

    @Test void ownershipIsRequiredForOwnerActionsEvenForReviewer() throws Exception {
        mvc.perform(post("/api/m2/_test/record/owner-action").header("Authorization", "Bearer " + login("applicant")))
                .andExpect(status().isOk());
        for (String user : List.of("other", "approver")) {
            mvc.perform(post("/api/m2/_test/record/owner-action").header("Authorization", "Bearer " + login(user))
                            .param("ownerUserId", user))
                    .andExpect(status().isForbidden());
        }
    }

    @Test void approvalRequiresPermissionScopeAndDifferentOwner() throws Exception {
        mvc.perform(post("/api/m2/_test/record/review").header("Authorization", "Bearer " + login("approver")))
                .andExpect(status().isOk());
        for (String user : List.of("applicant", "viewer", "foreign", "no-scope")) {
            mvc.perform(post("/api/m2/_test/record/review").header("Authorization", "Bearer " + login(user))
                            .param("departmentId", "dept-a"))
                    .andExpect(status().isForbidden());
        }
        mvc.perform(post("/api/m2/_test/self-review").header("Authorization", "Bearer " + login("approver")))
                .andExpect(status().isForbidden());
    }

    @Test void permissionAndScopeRevocationApplyToExistingSessions() throws Exception {
        String token = login("approver");
        jdbc.update("DELETE FROM m2_local_approval_scope WHERE user_id = 'approver'");
        mvc.perform(post("/api/m2/_test/record/review").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden());
        jdbc.update("DELETE FROM m2_local_permission WHERE user_id = 'approver'");
        mvc.perform(post("/api/m2/_test/apply").header("Authorization", "Bearer " + token))
                .andExpect(status().isForbidden());
    }

    @Test void tokensAreHashedAndLogoutRevokesOnlyThatSession() throws Exception {
        String first = login("applicant");
        String second = login("applicant");
        List<String> hashes = jdbc.queryForList("SELECT token_hash FROM m2_local_session", String.class);
        assertEquals(2, hashes.size());
        assertTrue(hashes.stream().allMatch(h -> h.matches("[0-9a-f]{64}")));
        assertFalse(hashes.contains(first));
        assertFalse(hashes.contains(second));
        mvc.perform(post("/api/m2/auth/logout").header("Authorization", "Bearer " + first))
                .andExpect(status().isOk()).andExpect(jsonPath("$.code").value("OK"));
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + first))
                .andExpect(status().isUnauthorized());
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + second))
                .andExpect(status().isOk());
    }

    @Test void expiryBoundaryIsExclusiveAndDatabaseTokenCanSurviveProviderRecreation() throws Exception {
        String token = login("applicant");
        // A new provider instance uses persisted sessions, not a hidden in-memory login map.
        LocalIdentityService replacement = new LocalIdentityService(jdbc, passwords, clock, 3600);
        assertEquals("applicant", replacement.authenticate(token).orElseThrow().userId());
        clock.now = clock.now.plusSeconds(3599);
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + token)).andExpect(status().isOk());
        clock.now = clock.now.plusSeconds(1);
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + token))
                .andExpect(status().isUnauthorized());
    }

    @Test void disabledAccountImmediatelyInvalidatesExistingToken() throws Exception {
        String token = login("applicant");
        jdbc.update("UPDATE m2_local_user SET enabled = FALSE WHERE id = 'applicant'");
        mvc.perform(get("/api/m2/auth/me").header("Authorization", "Bearer " + token))
                .andExpect(status().isUnauthorized());
    }

    @Test void devSeedIsExplicitIdempotentAndDoesNotResetCredentialsOrGrants() {
        MockEnvironment env = new MockEnvironment();
        for (String type : List.of("applicant", "approver", "viewer")) {
            env.setProperty("campus.m2.auth.seed-" + type + "-password", PASSWORD);
        }
        LocalAccountSeeder seeder = new LocalAccountSeeder(jdbc, passwords, env);
        TransactionTemplate tx = new TransactionTemplate(transactions);
        tx.executeWithoutResult(status -> seeder.run(null));
        String hash = jdbc.queryForObject("SELECT password_hash FROM m2_local_user WHERE id = 'm2-local-applicant'", String.class);
        assertNotEquals(PASSWORD, hash);
        assertTrue(passwords.matches(PASSWORD, hash));
        jdbc.update("DELETE FROM m2_local_permission WHERE user_id = 'm2-local-applicant'");
        env.setProperty("campus.m2.auth.seed-applicant-password", "another-test-only-password");
        tx.executeWithoutResult(status -> seeder.run(null));
        assertEquals(hash, jdbc.queryForObject("SELECT password_hash FROM m2_local_user WHERE id = 'm2-local-applicant'", String.class));
        assertEquals(0, jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_permission WHERE user_id = 'm2-local-applicant'", Integer.class));
        assertEquals(3, jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE id LIKE 'm2-local-%'", Integer.class));
    }

    @Test void devSeedWithoutPasswordsDoesNotWriteAccounts() {
        LocalAccountSeeder seeder = new LocalAccountSeeder(jdbc, passwords, new MockEnvironment());
        assertThrows(IllegalArgumentException.class, () -> seeder.run(null));
        assertEquals(0, jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE id LIKE 'm2-local-%'", Integer.class));
    }

    @Test void diagnosticsRemainPublicAndSeedIsDisabledInTestContext() throws Exception {
        mvc.perform(get("/api/m2/ping")).andExpect(status().isOk());
        assertEquals(0, jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE id LIKE 'm2-local-%'", Integer.class));
    }

    static class MutableClock extends Clock {
        Instant now = Instant.parse("2026-11-01T00:00:00Z");
        @Override public ZoneId getZone() { return ZoneOffset.UTC; }
        @Override public Clock withZone(ZoneId zone) { return Clock.fixed(now, zone); }
        @Override public Instant instant() { return now; }
    }

    @TestConfiguration
    static class Fixtures {
        @Bean @Primary MutableClock controlledClock() { return new MutableClock(); }
        @Bean PolicyProbe policyProbe(M2Authorization policy) { return new PolicyProbe(policy); }
    }

    /** Test-only routes exercise the real filter and policy, not nonexistent application features. */
    @RestController
    static class PolicyProbe {
        private final M2Authorization policy;
        PolicyProbe(M2Authorization policy) { this.policy = policy; }
        @PostMapping("/api/m2/_test/apply") ApiResponse<String> apply() {
            return ApiResponse.ok(policy.requireApplicant().userId());
        }
        @GetMapping("/api/m2/_test/record/read") ApiResponse<Void> read() {
            policy.requireReadable("applicant", "dept-a"); return ApiResponse.ok(null);
        }
        @PostMapping("/api/m2/_test/record/owner-action") ApiResponse<Void> owner() {
            policy.requireOwner("applicant"); return ApiResponse.ok(null);
        }
        @PostMapping("/api/m2/_test/record/review") ApiResponse<Void> review() {
            policy.requireApprover("applicant", "dept-a"); return ApiResponse.ok(null);
        }
        @PostMapping("/api/m2/_test/self-review") ApiResponse<Void> self() {
            policy.requireApprover("approver", "dept-a"); return ApiResponse.ok(null);
        }
    }
}
