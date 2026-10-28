package edu.campus.m2.security;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.sql.Timestamp;
import java.time.Clock;
import java.time.Instant;
import java.util.Base64;
import java.util.HexFormat;
import java.util.Optional;
import java.util.Set;
import java.util.HashSet;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class LocalIdentityService implements IdentityProvider {
    public record LoginResult(String token, String tokenType, long expiresIn, Instant expiresAt) {}
    private record Account(String id, String passwordHash, boolean enabled) {}

    private final JdbcTemplate jdbc;
    private final PasswordEncoder passwords;
    private final Clock clock;
    private final long ttlSeconds;
    private final SecureRandom random = new SecureRandom();
    private final String dummyHash;

    public LocalIdentityService(JdbcTemplate jdbc, PasswordEncoder passwords, Clock clock,
                               @Value("${campus.m2.auth.session-ttl-seconds:3600}") long ttlSeconds) {
        if (ttlSeconds < 1 || ttlSeconds > 86400) {
            throw new IllegalArgumentException("M2 session TTL must be between 1 and 86400 seconds");
        }
        this.jdbc = jdbc;
        this.passwords = passwords;
        this.clock = clock;
        this.ttlSeconds = ttlSeconds;
        this.dummyHash = passwords.encode("dummy-" + java.util.UUID.randomUUID());
    }

    @Transactional
    public LoginResult login(String username, String password) {
        if (username == null || !username.matches("[A-Za-z0-9_.-]{1,64}") || password == null
                || password.isEmpty() || password.getBytes(StandardCharsets.UTF_8).length > 72) {
            throw AccessProblem.invalidRequest();
        }
        var accounts = jdbc.query("SELECT id, password_hash, enabled FROM m2_local_user WHERE username = ?",
                (rs, row) -> new Account(rs.getString("id"), rs.getString("password_hash"), rs.getBoolean("enabled")),
                username);
        Account account = accounts.isEmpty() ? null : accounts.getFirst();
        boolean matches = passwords.matches(password, account == null ? dummyHash : account.passwordHash());
        if (account == null || !matches || !account.enabled()) throw AccessProblem.unauthorized();

        Instant now = clock.instant();
        Instant expiry = now.plusSeconds(ttlSeconds);
        byte[] bytes = new byte[32];
        random.nextBytes(bytes);
        String token = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
        jdbc.update("DELETE FROM m2_local_session WHERE expires_at <= ?", Timestamp.from(now));
        jdbc.update("INSERT INTO m2_local_session (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)",
                hash(token), account.id(), Timestamp.from(now), Timestamp.from(expiry));
        return new LoginResult(token, "Bearer", ttlSeconds, expiry);
    }

    @Override
    public Optional<CurrentUser> authenticate(String token) {
        if (token == null || !token.matches("[A-Za-z0-9_-]{43}")) return Optional.empty();
        var users = jdbc.query("""
                SELECT u.id, u.username, u.display_name, u.department_id
                FROM m2_local_session s JOIN m2_local_user u ON u.id = s.user_id
                WHERE s.token_hash = ? AND s.expires_at > ? AND u.enabled = TRUE
                """, (rs, row) -> new CurrentUser(rs.getString("id"), rs.getString("username"),
                rs.getString("display_name"), rs.getString("department_id"), Set.of(), Set.of()),
                hash(token), Timestamp.from(clock.instant()));
        if (users.isEmpty()) return Optional.empty();
        CurrentUser user = users.getFirst();
        Set<String> permissions = new HashSet<>(jdbc.queryForList(
                "SELECT permission FROM m2_local_permission WHERE user_id = ?", String.class, user.userId()));
        Set<String> scopes = new HashSet<>(jdbc.queryForList(
                "SELECT department_id FROM m2_local_approval_scope WHERE user_id = ?", String.class, user.userId()));
        return Optional.of(new CurrentUser(user.userId(), user.username(), user.displayName(),
                user.departmentId(), permissions, scopes));
    }

    public void logout(String token) {
        jdbc.update("DELETE FROM m2_local_session WHERE token_hash = ?", hash(token));
    }

    private static String hash(String token) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(token.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
