package edu.campus.m2.application;

import edu.campus.m2.room.RoomService;
import edu.campus.m2.room.RoomProblem;
import edu.campus.m2.security.M2Authorization;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.HexFormat;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;

/** Non-transactional coordinator so a duplicate-key loser is fully rolled back before reading the winning receipt. */
@Service
public class ApplicationSubmissionService {
    public record Request(String roomId, OffsetDateTime startTime, OffsetDateTime endTime, Integer attendeeCount, String purpose) {}
    public record Outcome(ApplicationReceipt receipt, boolean replayed) {}
    public record Canonical(String roomId, Instant startTime, Instant endTime, int attendeeCount, String purpose) {
        public RoomService.CheckRequest checkRequest() {
            return new RoomService.CheckRequest(startTime.atOffset(ZoneOffset.UTC), endTime.atOffset(ZoneOffset.UTC), attendeeCount);
        }
    }
    private final M2Authorization authorization;
    private final ApplicationStore store;
    private final ApplicationWriter writer;
    public ApplicationSubmissionService(M2Authorization authorization, ApplicationStore store, ApplicationWriter writer) {
        this.authorization = authorization; this.store = store; this.writer = writer;
    }
    public Outcome submit(String key, Request body) {
        var user = authorization.requireApplicant();
        if (key == null || !key.matches("[A-Za-z0-9._:-]{1,128}")) throw ApplicationProblem.invalid("必须提供1～128位有效Idempotency-Key");
        Canonical request = canonical(body);
        String hash = hash(request);
        var previous = store.find(user.userId(), key);
        if (previous.isPresent()) return replay(previous.get(), hash);
        try {
            return new Outcome(writer.create(user, key, hash, request), false);
        } catch (DuplicateKeyException | ApplicationProblem | RoomProblem error) {
            var winner = store.find(user.userId(), key);
            if (winner.isPresent()) return replay(winner.get(), hash);
            throw error;
        }
    }
    private Outcome replay(ApplicationStore.Existing previous, String hash) {
        if (!previous.requestHash().equals(hash)) throw ApplicationProblem.conflict("IDEMPOTENCY_KEY_REUSED", "同一幂等键不能用于不同申请内容");
        return new Outcome(previous.receipt(), true);
    }
    private Canonical canonical(Request body) {
        if (body == null || body.roomId() == null || !body.roomId().matches("[A-Za-z0-9._:-]{1,64}")
                || body.startTime() == null || body.endTime() == null || body.attendeeCount() == null
                || body.attendeeCount() < 1 || body.attendeeCount() > 10000 || body.purpose() == null) {
            throw ApplicationProblem.invalid("必须提供教室、带偏移的起止时间、人数和用途");
        }
        String purpose = body.purpose().strip();
        if (purpose.isEmpty() || purpose.codePointCount(0, purpose.length()) > 1000
                || body.startTime().getYear() < 1 || body.startTime().getYear() > 9999
                || body.endTime().getYear() < 1 || body.endTime().getYear() > 9999
                || !body.endTime().isAfter(body.startTime())) throw ApplicationProblem.invalid("用途须为1～1000字，时段必须有效且结束晚于开始");
        return new Canonical(body.roomId(), body.startTime().toInstant(), body.endTime().toInstant(), body.attendeeCount(), purpose);
    }
    private String hash(Canonical request) {
        String canonical = String.join("\n", request.roomId(), request.startTime().toString(), request.endTime().toString(),
                Integer.toString(request.attendeeCount()), request.purpose());
        try { return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(canonical.getBytes(StandardCharsets.UTF_8))); }
        catch (NoSuchAlgorithmException impossible) { throw new IllegalStateException(impossible); }
    }
}
