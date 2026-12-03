package edu.campus.notification;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mail.MailSendException;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mail.javamail.JavaMailSender;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.transaction.annotation.Transactional;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class MailDeliveryTest {
    @Autowired JdbcTemplate db;
    @Autowired Notifications notifications;
    @Autowired MailDelivery delivery;
    @MockitoBean JavaMailSender mail;

    @Test void duplicateEventsAndTransportRetryDeliverOneLogicalNotification() {
        db.update("UPDATE notification_outbox SET next_attempt=now()+interval '1 day' WHERE status='PENDING'");
        db.update("INSERT INTO identity_account VALUES ('mail-test','测试','CS','STUDENT','unused')");
        db.update("INSERT INTO notification_contact VALUES ('mail-test','receiver@campus.test')");
        notifications.enqueue("before:R1","mail-test","预约提醒","请按时到场");
        notifications.enqueue("before:R1","mail-test","预约提醒","请按时到场");
        doThrow(new MailSendException("temporary")).doNothing().when(mail).send(any(SimpleMailMessage.class));
        assertTrue(delivery.deliverNext());
        assertEquals("PENDING",status());
        assertFalse(delivery.deliverNext());
        db.update("UPDATE notification_outbox SET next_attempt=now() WHERE username='mail-test'");
        assertTrue(delivery.deliverNext());
        assertEquals("SENT",status());
        assertEquals(2,db.queryForObject("SELECT attempts FROM notification_outbox WHERE username='mail-test'",Integer.class));
        assertFalse(delivery.deliverNext());
    }

    private String status() {
        return db.queryForObject("SELECT status FROM notification_outbox WHERE username='mail-test'",String.class);
    }
}
