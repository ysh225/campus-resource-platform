package edu.campus.approval;

import static org.assertj.core.api.Assertions.assertThat;

import java.sql.Timestamp;
import java.time.Clock;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class ApprovalRepairNoticesTest {
    @Autowired ApprovalRepairNotices notices;
    @Autowired JdbcTemplate db;
    @Autowired Clock clock;

    @Test
    void openingSnapshotNotifiesItsApplicantAndScopedManagersEvenOnDelayedReplay() {
        String room = "notice-test-room";
        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)", room, room);
        db.update("""
                INSERT INTO identity_account(username,display_name,department,role,password_hash) VALUES
                ('notice-applicant','甲','CS','STAFF','unused'),('notice-venue','乙','CS','STAFF','unused'),
                ('notice-outsider','丙','ART','STAFF','unused')
                """);
        db.update("""
                INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES
                ('notice-venue','场地审批','ROOM','notice-test-room'),
                ('notice-outsider','场地审批','DEPARTMENT','ART')
                """);
        UUID active = application(room, "APPROVED", 3600);
        UUID ended = application(room, "APPROVED", -3600);
        UUID pending = application(room, "DEPT_PENDING", 3600);
        UUID laterApproval = application(room, "APPROVED", 7200);
        UUID ticket = UUID.randomUUID();
        notices.notifyAffected(room, ticket, "BX-009271", "CS", List.of(active));
        notices.notifyAffected(room, ticket, "BX-009271", "CS", List.of(active));
        String prefix = "M3:" + ticket + ":ROOM_APPLICATION:";
        var recipients = db.queryForList("SELECT username FROM notification_outbox WHERE business_key=?",
                String.class, prefix + active);
        assertThat(recipients).containsOnlyOnce("notice-applicant","notice-venue").doesNotContain("notice-outsider");
        String reference = db.queryForObject("SELECT reference FROM room_application WHERE id=?", String.class, active);
        var messages = db.queryForList("SELECT body FROM notification_outbox WHERE business_key=?",
                String.class, prefix + active);
        assertThat(messages).allSatisfy(body -> assertThat(body).contains(reference, "BX-009271")
                .doesNotContain(active.toString(), ticket.toString()));
        assertThat(db.queryForObject("SELECT count(*) FROM notification_outbox WHERE business_key IN (?,?,?)",
                Integer.class, prefix + ended, prefix + pending, prefix + laterApproval)).isZero();
        assertThat(db.queryForObject("SELECT status FROM room_application WHERE id=?", String.class, active))
                .isEqualTo("APPROVED");
    }

    private UUID application(String room, String status, int offset) {
        var id = UUID.randomUUID();
        var start = clock.instant().plusSeconds(offset);
        db.update("""
                INSERT INTO room_application(id,room_id,room_name,applicant,department,starts_at,ends_at,
                       purpose,submitted_at,deadline,status)
                VALUES (?,?,?,'notice-applicant','CS',?,?,'测试',?,?,?)
                """, id, room, room, Timestamp.from(start), Timestamp.from(start.plusSeconds(1800)),
                Timestamp.from(start.minusSeconds(7200)), Timestamp.from(start.minusSeconds(3600)), status);
        return id;
    }
}
