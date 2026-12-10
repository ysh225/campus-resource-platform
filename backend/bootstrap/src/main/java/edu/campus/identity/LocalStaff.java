package edu.campus.identity;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.context.annotation.Profile;
import org.springframework.core.annotation.Order;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

@Component
@Profile("local")
@Order(20)
public class LocalStaff implements ApplicationRunner {
    private final JdbcTemplate jdbc;
    private final PasswordEncoder passwords;
    private final String password;

    LocalStaff(
            JdbcTemplate jdbc,
            PasswordEncoder passwords,
            @Value("${CAMPUS_DEMO_PASSWORD:}") String password) {
        this.jdbc = jdbc;
        this.passwords = passwords;
        this.password = password;
    }

    @Override
    @Transactional
    public void run(ApplicationArguments args) {
        if (password.isBlank()) return;
        add("applicant", "活动申请人", "教室申请", "ALL", "");
        add("deptreview", "院系审批人", "院系审批", "DEPARTMENT", "CS");
        add("venuereview", "场地审批人", "场地审批", "ALL", "");
        add("sysadmin", "系统管理员", "系统管理员", "ALL", "");
        add("dispatcher", "物业调度员", "物业调度", "ALL", "");
        add("tech1", "维修员一", "维修人员", "ALL", "");
        add("tech2", "维修员二", "维修人员", "ALL", "");
        add("ops", "运营人员", "运营查看", "ALL", "");
    }

    private void add(String name, String display, String role, String scope, String value) {
        int inserted =
                jdbc.update(
                        """
INSERT INTO identity_account(username,display_name,department,role,password_hash)
VALUES (?,?,'CS','STAFF',?) ON CONFLICT (username) DO NOTHING
""",
                        name,
                        display,
                        passwords.encode(password));
        // Reboots preserve authorization changes made after the original seed.
        if (inserted == 1)
            jdbc.update(
                    "INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES"
                        + " (?,?,?,?)",
                    name,
                    role,
                    scope,
                    value);
    }
}
