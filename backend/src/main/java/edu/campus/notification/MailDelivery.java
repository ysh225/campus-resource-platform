package edu.campus.notification;

import java.util.List;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mail.MailException;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mail.javamail.JavaMailSender;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class MailDelivery {
    private record Letter(long id, int attempts, String to, String subject, String body) {}
    private final JdbcTemplate db;
    private final JavaMailSender sender;
    private final String from;
    MailDelivery(JdbcTemplate db, JavaMailSender sender, @Value("${campus.mail.from}") String from) {
        this.db = db;
        this.sender = sender;
        this.from = from;
    }

    // Lock one item at a time. SMTP timeouts bound how long the row remains claimed.
    @Transactional
    public boolean deliverNext() {
        List<Letter> rows = db.query("""
            SELECT n.id,n.attempts,c.email,n.subject,n.body FROM notification_outbox n
            LEFT JOIN notification_contact c ON c.username=n.username
            WHERE n.status='PENDING' AND n.next_attempt<=now()
            ORDER BY n.next_attempt,n.id LIMIT 1 FOR UPDATE OF n SKIP LOCKED
            """, (r,i) -> new Letter(r.getLong("id"),r.getInt("attempts"),r.getString("email"),
                r.getString("subject"),r.getString("body")));
        if (rows.isEmpty()) return false;
        Letter item = rows.getFirst();
        if (item.to() == null) {
            retry(item, "收件人未配置邮箱");
            return true;
        }
        SimpleMailMessage message = new SimpleMailMessage();
        message.setFrom(from);
        message.setTo(item.to());
        message.setSubject(item.subject());
        message.setText(item.body());
        try {
            sender.send(message);
        } catch (MailException ex) {
            retry(item, ex.getClass().getSimpleName());
            return true;
        }
        db.update("UPDATE notification_outbox SET status='SENT',attempts=attempts+1,sent_at=now(),last_error=NULL WHERE id=?", item.id());
        return true;
    }

    private void retry(Letter item, String reason) {
        int attempt = item.attempts()+1;
        long seconds = Math.min(3600, 15L << Math.min(8, attempt-1));
        db.update("""
            UPDATE notification_outbox SET attempts=?,status=?,last_error=?,
              next_attempt=now()+(? * interval '1 second') WHERE id=?
            """, attempt, attempt >= 8 ? "FAILED" : "PENDING", reason, seconds, item.id());
    }
}
