package edu.campus.m2.security;

import java.nio.charset.StandardCharsets;
import java.util.List;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Profile;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

/** Opt-in development fixtures, separate from Flyway structure migrations. Never logs passwords. */
@org.springframework.core.annotation.Order(10)
@Component
@Profile("dev")
@ConditionalOnProperty(name = "campus.m2.auth.seed-enabled", havingValue = "true")
public class LocalAccountSeeder implements ApplicationRunner {
    private final JdbcTemplate jdbc;
    private final PasswordEncoder passwords;
    private final Environment environment;

    public LocalAccountSeeder(JdbcTemplate jdbc, PasswordEncoder passwords, Environment environment) {
        this.jdbc = jdbc;
        this.passwords = passwords;
        this.environment = environment;
    }

    @Override
    @Transactional
    public void run(ApplicationArguments args) {
        for (String type : List.of("applicant", "approver", "viewer")) {
            String password = environment.getProperty("campus.m2.auth.seed-" + type + "-password");
            if (password == null || password.length() < 12 || password.getBytes(StandardCharsets.UTF_8).length > 72) {
                throw new IllegalArgumentException("M2 seed passwords must contain 12 characters to 72 UTF-8 bytes");
            }
        }
        seed("applicant", "申请演示用户", List.of(M2Authorization.APPLY), List.of());
        seed("approver", "审批演示用户", List.of(M2Authorization.REVIEW), List.of("dept-software"));
        seed("viewer", "无申请权限演示用户", List.of(), List.of());
    }

    private void seed(String type, String displayName, List<String> permissions, List<String> scopes) {
        String id = "m2-local-" + type;
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE username = ?", Integer.class,
                "m2-" + type);
        // Re-running seeding never resets an existing account's password or grants.
        if (count != null && count > 0) return;
        String password = environment.getRequiredProperty("campus.m2.auth.seed-" + type + "-password");
        jdbc.update("INSERT INTO m2_local_user (id, username, password_hash, display_name, department_id, enabled) "
                        + "VALUES (?, ?, ?, ?, ?, TRUE)", id, "m2-" + type, passwords.encode(password),
                displayName, "dept-software");
        for (String permission : permissions) {
            jdbc.update("INSERT INTO m2_local_permission (user_id, permission) VALUES (?, ?)", id, permission);
        }
        for (String scope : scopes) {
            jdbc.update("INSERT INTO m2_local_approval_scope (user_id, department_id) VALUES (?, ?)", id, scope);
        }
    }
}
