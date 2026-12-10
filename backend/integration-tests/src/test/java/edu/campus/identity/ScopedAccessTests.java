package edu.campus.identity;

import static org.assertj.core.api.Assertions.*;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.security.Principal;
import java.util.List;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class ScopedAccessTests {
    @Autowired AccessController api;
    @Autowired AccessRules rules;
    @Autowired JdbcTemplate jdbc;

    @Test
    void scopeAndRevocationApplyImmediatelyAndAdminCannotGrantItself() {
        Principal admin = () -> "rbac-admin";
        jdbc.update(
                """
INSERT INTO identity_account(username,display_name,department,role,password_hash)
VALUES ('rbac-admin','Admin','CS','STAFF','unused'),('rbac-user','User','CS','STAFF','unused')
""");
        jdbc.update(
                "INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES"
                    + " ('rbac-admin','系统管理员','ALL','')");
        assertThatThrownBy(() -> api.catalog(() -> "rbac-user"))
                .isInstanceOf(ResponseStatusException.class);
        api.createRole(
                admin,
                new AccessController.Role("学院场地人员", List.of("ROOM_MANAGE", "OPERATIONS_READ")));
        api.grant(
                admin, new AccessController.GrantInput("rbac-user", "学院场地人员", "DEPARTMENT", "CS"));
        assertThat(rules.allows("rbac-user", "ROOM_MANAGE", "science-101", "CS")).isTrue();
        assertThat(rules.allows("rbac-user", "ROOM_MANAGE", "music-101", "ART")).isFalse();
        assertThat(rules.allows("rbac-user", "ROOM_MANAGE", null, null)).isFalse();
        assertThatThrownBy(
                        () ->
                                api.grant(
                                        admin,
                                        new AccessController.GrantInput(
                                                "rbac-admin", "运营查看", "ALL", "")))
                .isInstanceOf(ResponseStatusException.class);
        long id =
                jdbc.queryForObject(
                        "SELECT id FROM access_grant WHERE username='rbac-user'", Long.class);
        api.revoke(admin, id);
        assertThat(rules.has("rbac-user", "ROOM_MANAGE")).isFalse();
    }
}
