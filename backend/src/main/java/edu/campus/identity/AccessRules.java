package edu.campus.identity;

import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;

@Service
public class AccessRules {
    public static final List<String> PERMISSIONS =
            List.of(
                    "SEAT_BOOK",
                    "ROOM_MANAGE",
                    "OPERATIONS_READ",
                    "SETTINGS_MANAGE",
                    "AUTH_MANAGE",
                    "ROOM_APPLY",
                    "DEPT_APPROVE",
                    "VENUE_APPROVE",
                    "AUDIT_READ",
                    "REPAIR_DISPATCH",
                    "REPAIR_WORK");

    private record Grant(String permission, String scope, String value) {
        boolean covers(String room, String department) {
            return switch (scope) {
                case "ALL" -> true;
                case "ROOM" -> value.equals(room);
                case "DEPARTMENT" -> value.equals(department);
                default -> false;
            };
        }
    }

    private final JdbcTemplate jdbc;

    public AccessRules(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    private List<Grant> grants(String user) {
        return jdbc.query(
                """
                SELECT permission, scope, scope_value FROM identity_effective_permission WHERE username=?
                """,
                (rs, n) -> new Grant(rs.getString(1), rs.getString(2), rs.getString(3)),
                user);
    }

    /** Accounts authorized to act on this room, including users with overlapping grants. */
    public List<String> usersWith(String permission, String room, String department) {
        return jdbc.queryForList(
                """
                SELECT DISTINCT username FROM identity_effective_permission
                WHERE permission=? AND (scope='ALL' OR (scope='ROOM' AND scope_value=?)
                       OR (scope='DEPARTMENT' AND scope_value=?))
                ORDER BY username
                """,
                String.class, permission, room, department);
    }

    /** Permission snapshot used to check a list consistently within a single request. */
    public final class Snapshot {
        private final List<Grant> entries;

        private Snapshot(List<Grant> entries) {
            this.entries = entries;
        }

        public boolean has(String permission) {
            return entries.stream().anyMatch(g -> g.permission().equals(permission));
        }

        public boolean allows(String permission, String room, String department) {
            return entries.stream()
                    .anyMatch(g -> g.permission().equals(permission) && g.covers(room, department));
        }
    }

    public Snapshot snapshot(String user) {
        return new Snapshot(grants(user));
    }

    public List<String> permissions(String user) {
        return grants(user).stream().map(Grant::permission).distinct().sorted().toList();
    }

    public boolean has(String user, String permission) {
        return permissions(user).contains(permission);
    }

    public boolean allows(String user, String permission, String room, String department) {
        return snapshot(user).allows(permission, room, department);
    }

    public void require(String user, String permission, String room, String department) {
        if (!allows(user, permission, room, department))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "当前账号无权操作该资源");
    }
}
