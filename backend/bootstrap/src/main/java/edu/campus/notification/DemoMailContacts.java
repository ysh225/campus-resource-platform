package edu.campus.notification;

import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.context.annotation.Profile;
import org.springframework.core.annotation.Order;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

@Component
@Profile("local")
@Order(999)
public class DemoMailContacts implements ApplicationRunner {
    private final JdbcTemplate db;
    DemoMailContacts(JdbcTemplate db) { this.db = db; }
    public void run(ApplicationArguments args) {
        db.update("""
            INSERT INTO notification_contact(username,email)
            SELECT username,username||'@campus.test' FROM identity_account
            ON CONFLICT (username) DO NOTHING
            """);
    }
}
