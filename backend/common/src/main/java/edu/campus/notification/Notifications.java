package edu.campus.notification;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

@Service
public class Notifications {
    private final JdbcTemplate db;
    public Notifications(JdbcTemplate db) { this.db = db; }

    public void enqueue(String uniqueKey, String username, String subject, String body) {
        db.update("""
            INSERT INTO notification_outbox(business_key,username,subject,body) VALUES (?,?,?,?)
            ON CONFLICT (business_key,username) DO NOTHING
            """, uniqueKey, username, subject, body);
    }
}
