package edu.campus.identity;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class RepairPermissionsTest {
    @Autowired AccessRules rules;
    @Autowired JdbcTemplate db;

    @Test
    void recipientsReflectOverlappingGrantsScopeAndRevocation() {
        db.update("""
                INSERT INTO identity_account(username, display_name, department, role, password_hash)
                VALUES ('scope-tech','One','CS','STAFF','unused'), ('arts-tech','Two','ART','STAFF','unused')
                """);
        db.update("""
                INSERT INTO access_grant(username, role_name, scope, scope_value) VALUES
                ('scope-tech','维修人员','DEPARTMENT','CS'), ('scope-tech','维修人员','ROOM','lab-scope'),
                ('arts-tech','维修人员','DEPARTMENT','ART')
                """);
        assertThat(rules.usersWith("REPAIR_WORK","lab-scope","CS"))
                .containsOnlyOnce("scope-tech").doesNotContain("arts-tech");
        assertThat(rules.allows("scope-tech","REPAIR_WORK","lab-scope","CS")).isTrue();
        db.update("DELETE FROM access_grant WHERE username='scope-tech'");
        assertThat(rules.usersWith("REPAIR_WORK","lab-scope","CS")).doesNotContain("scope-tech");
    }
}
