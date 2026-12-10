package edu.campus.identity;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.util.UUID;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.web.MockHttpSession;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.transaction.annotation.Transactional;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
@Transactional
class IdentityHttpTests {
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate jdbc;
    @Autowired PasswordEncoder passwords;
    @Autowired ObjectMapper json;

    private final String username = "test-" + UUID.randomUUID();
    private final String password = UUID.randomUUID().toString();

    @BeforeEach
    void createAccount() {
        jdbc.update("""
            INSERT INTO identity_account(username, display_name, department, role, password_hash)
            VALUES (?, '测试学生', 'CS', 'STUDENT', ?)
            """, username, passwords.encode(password));
    }

    @Test
    void sessionIsRequiredAndLoginNeedsCsrf() throws Exception {
        mvc.perform(get("/api/me")).andExpect(status().isUnauthorized());
        mvc.perform(post("/api/login").param("username", username).param("password", password))
            .andExpect(status().isForbidden());
    }

    @Test
    void incorrectPasswordDoesNotCreateAnAuthenticatedSession() throws Exception {
        MockHttpSession session = new MockHttpSession();
        JsonNode csrf = csrfFor(session);
        mvc.perform(post("/api/login").session(session)
                .header(csrf.get("headerName").asText(), csrf.get("token").asText())
                .param("username", username).param("password", password + "-wrong"))
            .andExpect(status().isUnauthorized()).andExpect(jsonPath("$.message").value("账号或密码错误"));
        mvc.perform(get("/api/me").session(session)).andExpect(status().isUnauthorized());
    }

    @Test
    void loginReturnsCurrentAccountAndLogoutInvalidatesSession() throws Exception {
        MockHttpSession session = new MockHttpSession();
        JsonNode first = csrfFor(session);
        mvc.perform(post("/api/login").session(session)
                .header(first.get("headerName").asText(), first.get("token").asText())
                .param("username", username).param("password", password))
            .andExpect(status().isOk()).andExpect(jsonPath("$.username").value(username))
            .andExpect(jsonPath("$.password_hash").doesNotExist());
        mvc.perform(get("/api/me").session(session)).andExpect(status().isOk())
            .andExpect(jsonPath("$.role").value("STUDENT")).andExpect(jsonPath("$.department").value("CS"))
            .andExpect(jsonPath("$.displayName").value("测试学生"));

        mvc.perform(post("/api/logout").session(session)).andExpect(status().isForbidden());
        mvc.perform(post("/api/logout").session(session)
                .header(first.get("headerName").asText(), first.get("token").asText()))
            .andExpect(status().isForbidden());
        JsonNode next = csrfFor(session);
        mvc.perform(post("/api/logout").session(session)
                .header(next.get("headerName").asText(), next.get("token").asText()))
            .andExpect(status().isNoContent());
        assertThat(session.isInvalid()).isTrue();
    }

    @Test
    void localSeedIsOptInAndPreservesPasswordsOnRestart() {
        // Use this connection's temporary table even if a shared test database has sample accounts.
        jdbc.execute("CREATE TEMP TABLE identity_account (LIKE public.identity_account INCLUDING ALL) ON COMMIT DROP");
        new LocalAccounts(jdbc, passwords, "").run(null);
        assertThat(jdbc.queryForObject("SELECT count(*) FROM identity_account", Integer.class)).isZero();

        new LocalAccounts(jdbc, passwords, password).run(null);
        assertThat(jdbc.queryForList("SELECT username FROM identity_account ORDER BY username", String.class))
            .containsExactly("admin", "student1", "student2");
        assertThat(jdbc.queryForObject("SELECT role FROM identity_account WHERE username='admin'", String.class))
            .isEqualTo("ROOM_ADMIN");
        String hash = jdbc.queryForObject("SELECT password_hash FROM identity_account WHERE username='admin'", String.class);
        assertThat(passwords.matches(password, hash)).isTrue();

        new LocalAccounts(jdbc, passwords, password + "-different").run(null);
        assertThat(jdbc.queryForObject("SELECT password_hash FROM identity_account WHERE username='admin'", String.class))
            .isEqualTo(hash);
    }

    private JsonNode csrfFor(MockHttpSession session) throws Exception {
        MvcResult result = mvc.perform(get("/api/csrf").session(session)).andExpect(status().isOk())
            .andExpect(jsonPath("$.token").isNotEmpty()).andExpect(jsonPath("$.headerName").isNotEmpty())
            .andReturn();
        return json.readTree(result.getResponse().getContentAsByteArray());
    }
}
