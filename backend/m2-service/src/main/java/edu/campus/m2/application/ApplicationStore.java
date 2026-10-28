package edu.campus.m2.application;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.util.Optional;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

@Repository
public class ApplicationStore {
    public record Existing(String requestHash, ApplicationReceipt receipt) {}
    private final JdbcTemplate jdbc;
    private final ObjectMapper json;
    public ApplicationStore(JdbcTemplate jdbc, ObjectMapper json) { this.jdbc = jdbc; this.json = json; }
    public Optional<Existing> find(String applicantId, String key) {
        return jdbc.query("SELECT request_hash, submission_snapshot FROM m2_application WHERE applicant_id = ? AND idempotency_key_hash = ?",
                (rs, row) -> new Existing(rs.getString(1), decode(rs.getString(2))), applicantId, keyHash(key)).stream().findFirst();
    }
    public void insert(ApplicationReceipt receipt, String key, String hash) {
        jdbc.update("""
                INSERT INTO m2_application (id, applicant_id, applicant_name, applicant_department_id, room_id, room_department_id,
                start_time_utc, end_time_utc, attendee_count, purpose, status, current_step, approval_deadline_utc, created_at_utc,
                version, policy_id, policy_version, idempotency_key_hash, request_hash, submission_snapshot)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, receipt.applicationId(), receipt.applicantId(), receipt.applicantName(), receipt.applicantDepartmentId(),
                receipt.room().id(), receipt.room().departmentId(), utc(receipt.startTime()), utc(receipt.endTime()),
                receipt.attendeeCount(), receipt.purpose(), receipt.status().name(), receipt.currentStep(), utc(receipt.approvalDeadline()),
                utc(receipt.createdAt()), receipt.version(), receipt.policy().policyId(), receipt.policy().version(), keyHash(key), hash, encode(receipt));
        for (ApplicationReceipt.Stage stage : receipt.stages()) {
            jdbc.update("""
                    INSERT INTO m2_application_stage (application_id, step_number, name, approver_id, approver_name, timeout_minutes,
                    status, deadline_utc, version) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
                    """, receipt.applicationId(), stage.stepNumber(), stage.name(), stage.approverId(), stage.approverName(),
                    stage.timeoutMinutes(), stage.status().name(), utc(stage.deadline()));
        }
    }
    private String keyHash(String key) {
        try {
            return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256")
                    .digest(key.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException impossible) { throw new IllegalStateException(impossible); }
    }
    private LocalDateTime utc(Instant value) { return value == null ? null : LocalDateTime.ofInstant(value, ZoneOffset.UTC); }
    private String encode(ApplicationReceipt value) {
        try { return json.writeValueAsString(value); }
        catch (JsonProcessingException error) { throw new IllegalStateException("Cannot encode application receipt", error); }
    }
    private ApplicationReceipt decode(String value) {
        try { return json.readValue(value, ApplicationReceipt.class); }
        catch (JsonProcessingException error) { throw new IllegalStateException("Cannot decode application receipt", error); }
    }
}
