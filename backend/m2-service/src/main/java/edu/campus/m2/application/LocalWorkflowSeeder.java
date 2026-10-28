package edu.campus.m2.application;

import edu.campus.m2.security.M2Authorization;
import java.nio.charset.StandardCharsets;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Profile;
import org.springframework.core.annotation.Order;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

@Component
@Profile("dev")
@Order(30)
@ConditionalOnProperty(name = "campus.m2.workflow.seed-enabled", havingValue = "true")
public class LocalWorkflowSeeder implements ApplicationRunner {
    private final JdbcTemplate jdbc;
    private final PasswordEncoder passwords;
    private final Environment environment;
    public LocalWorkflowSeeder(JdbcTemplate jdbc, PasswordEncoder passwords, Environment environment) {
        this.jdbc = jdbc; this.passwords = passwords; this.environment = environment;
    }
    @Override @Transactional
    public void run(ApplicationArguments args) {
        String password = environment.getProperty("campus.m2.workflow.final-approver-password");
        if (password == null || password.length() < 12 || password.getBytes(StandardCharsets.UTF_8).length > 72) {
            throw new IllegalArgumentException("M2 final approver seed password must contain 12 characters to 72 UTF-8 bytes");
        }
        if (jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE id = 'm2-local-approver'", Integer.class) != 1) {
            throw new IllegalStateException("Seed the M2 local identity accounts before the sample workflow");
        }
        if (jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_user WHERE id = 'm2-local-final-approver'", Integer.class) == 0) {
            jdbc.update("INSERT INTO m2_local_user VALUES (?, ?, ?, ?, ?, TRUE)", "m2-local-final-approver", "m2-final-approver",
                    passwords.encode(password), "终审演示用户", "dept-software");
            jdbc.update("INSERT INTO m2_local_permission VALUES (?, ?)", "m2-local-final-approver", M2Authorization.REVIEW);
            jdbc.update("INSERT INTO m2_local_approval_scope VALUES (?, ?)", "m2-local-final-approver", "dept-software");
        }
        String policy = "m2-policy-software-v1";
        if (jdbc.queryForObject("SELECT COUNT(*) FROM m2_approval_policy WHERE id = ?", Integer.class, policy) == 0) {
            jdbc.update("INSERT INTO m2_approval_policy VALUES (?, ?, ?, ?, TRUE, ?, ?)", policy, "dept-software", 1,
                    "软件学院两级审批示例", 1440, 30);
            jdbc.update("INSERT INTO m2_approval_policy_step VALUES (?, ?, ?, ?, ?)", policy, 1, "院系初审", "m2-local-approver", 720);
            jdbc.update("INSERT INTO m2_approval_policy_step VALUES (?, ?, ?, ?, ?)", policy, 2, "教室终审", "m2-local-final-approver", 720);
        }
        if (jdbc.queryForObject("SELECT COUNT(*) FROM m2_approval_route WHERE department_id = 'dept-software'", Integer.class) == 0) {
            jdbc.update("INSERT INTO m2_approval_route VALUES (?, ?)", "dept-software", policy);
        }
    }
}
