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
@Order(0)
public class LocalAccounts implements ApplicationRunner {
    private final JdbcTemplate jdbc;
    private final PasswordEncoder encoder;
    private final String demoPassword;

    LocalAccounts(JdbcTemplate jdbc, PasswordEncoder encoder,
                  @Value("${CAMPUS_DEMO_PASSWORD:}") String demoPassword) {
        this.jdbc = jdbc;
        this.encoder = encoder;
        this.demoPassword = demoPassword;
    }

    @Override
    @Transactional
    public void run(ApplicationArguments args) {
        if (demoPassword.isBlank()) {
            return;
        }
        insert("student1", "林同学", "STUDENT");
        insert("student2", "周同学", "STUDENT");
        insert("admin", "教室管理员", "ROOM_ADMIN");
    }

    private void insert(String username, String displayName, String role) {
        jdbc.update("""
            INSERT INTO identity_account(username, display_name, department, role, password_hash)
            VALUES (?, ?, 'CS', ?, ?) ON CONFLICT (username) DO NOTHING
            """, username, displayName, role, encoder.encode(demoPassword));
    }
}
