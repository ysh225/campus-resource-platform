package edu.campus.identity;

import edu.campus.audit.AuditLog;
import com.fasterxml.jackson.annotation.JsonInclude;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.security.Principal;
import java.util.List;
import java.util.Map;
import java.util.Set;

@RestController
@RequestMapping("/api/access")
class AccessController {
    record Role(String name, List<String> permissions) {}

    record RoleOption(String name, List<String> permissions,
                      @JsonInclude(JsonInclude.Include.NON_NULL)
                      String displayName) {}

    record GrantInput(String username, String role, String scope, String scopeValue) {}

    record Grant(long id, String username, String role, String scope, String scopeValue) {}

    record Account(String username, String displayName, String department) {}
    record GrantRoom(String id, String name, String building, Integer floor, String roomNumber, boolean enabled) {}

    private final JdbcTemplate jdbc;
    private final AccessRules rules;
    private final AuditLog audit;

    AccessController(JdbcTemplate jdbc, AccessRules rules, AuditLog audit) {
        this.jdbc = jdbc;
        this.rules = rules;
        this.audit = audit;
    }

    private void authorize(Principal actor) {
        rules.require(actor.getName(), "AUTH_MANAGE", null, null);
    }

    @GetMapping("/catalog")
    @Transactional(readOnly = true)
    Map<String, Object> catalog(Principal actor) {
        authorize(actor);
        List<RoleOption> roles =
                jdbc.query(
                        "SELECT name,display_name FROM access_role ORDER BY coalesce(display_name,name),name",
                        (rs, n) -> {
                            String name = rs.getString(1);
                            return new RoleOption(
                                    name,
                                    jdbc.queryForList(
                                            "SELECT permission FROM access_role_permission WHERE"
                                                + " role_name=? ORDER BY permission",
                                            String.class,
                                            name), rs.getString("display_name"));
                        });
        List<Account> accounts =
                jdbc.query(
                        "SELECT username,display_name,department FROM identity_account ORDER BY"
                            + " username",
                        (r, n) -> new Account(r.getString(1), r.getString(2), r.getString(3)));
        List<Grant> grants =
                jdbc.query(
                        "SELECT id,username,role_name,scope,scope_value FROM access_grant ORDER BY"
                            + " id",
                        (r, n) ->
                                new Grant(
                                        r.getLong(1),
                                        r.getString(2),
                                        r.getString(3),
                                        r.getString(4),
                                        r.getString(5)));
        List<GrantRoom> rooms = jdbc.query("""
                SELECT id,name,building,floor,room_number,enabled FROM seat_room ORDER BY name,id
                """, (r, n) -> new GrantRoom(r.getString("id"), r.getString("name"), r.getString("building"),
                        r.getObject("floor", Integer.class), r.getString("room_number"), r.getBoolean("enabled")));
        return Map.of(
                "rooms", rooms,
                "permissions",
                AccessRules.PERMISSIONS,
                "accounts",
                accounts,
                "roles",
                roles,
                "grants",
                grants);
    }

    @PostMapping("/roles")
    @ResponseStatus(HttpStatus.CREATED)
    @Transactional
    void createRole(Principal actor, @RequestBody Role input) {
        authorize(actor);
        if (input.name() == null
                || input.name().isBlank()
                || input.name().strip().length() > 80
                || input.permissions() == null
                || input.permissions().isEmpty()
                || input.permissions().stream()
                        .anyMatch(p -> p == null || !AccessRules.PERMISSIONS.contains(p)))
            throw bad("请填写角色名称并选择有效权限");
        String name = input.name().strip();
        if (jdbc.update("INSERT INTO access_role(name) VALUES (?) ON CONFLICT DO NOTHING", name)
                == 0) throw new ResponseStatusException(HttpStatus.CONFLICT, "角色名称已存在");
        for (String permission : Set.copyOf(input.permissions()))
            jdbc.update("INSERT INTO access_role_permission VALUES (?,?)", name, permission);
        audit.record(
                actor.getName(),
                "ROLE_CREATED",
                "ROLE",
                name,
                String.join(",", input.permissions()));
    }

    @PostMapping("/grants")
    @ResponseStatus(HttpStatus.CREATED)
    @Transactional
    void grant(Principal actor, @RequestBody GrantInput input) {
        authorize(actor);
        protectSelf(actor, input.username());
        if (!exists(
                        "SELECT EXISTS(SELECT 1 FROM identity_account WHERE username=?)",
                        input.username())
                || !exists("SELECT EXISTS(SELECT 1 FROM access_role WHERE name=?)", input.role()))
            throw bad("请选择有效账号与角色");
        String value = input.scopeValue() == null ? "" : input.scopeValue().strip();
        boolean valid =
                switch (input.scope() == null ? "" : input.scope()) {
                    case "ALL" -> value.isEmpty();
                    case "DEPARTMENT" ->
                            exists(
                                    "SELECT EXISTS(SELECT 1 FROM identity_account WHERE"
                                        + " department=? UNION ALL SELECT 1 FROM seat_room WHERE"
                                        + " department=?)",
                                    value,
                                    value);
                    case "ROOM" ->
                            exists(
                                    "SELECT EXISTS(SELECT 1 FROM seat_room WHERE id=? AND enabled)",
                                    value);
                    default -> false;
                };
        if (!valid) throw bad("授权范围无效");
        if (!"ALL".equals(input.scope())
                && exists(
                        """
                        SELECT EXISTS(SELECT 1 FROM access_role_permission WHERE role_name=?
                                AND permission IN ('AUTH_MANAGE','SETTINGS_MANAGE','AUDIT_READ'))
                        """,
                        input.role())) throw bad("平台管理权限需要全校范围");
        int count =
                jdbc.update(
                        """
INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,?,?)
ON CONFLICT DO NOTHING
""",
                        input.username(),
                        input.role(),
                        input.scope(),
                        value);
        if (count == 0) throw new ResponseStatusException(HttpStatus.CONFLICT, "该授权已存在");
        audit.record(
                actor.getName(),
                "GRANT_ADDED",
                "ACCOUNT",
                input.username(),
                input.role() + " " + input.scope() + " " + value);
    }

    @DeleteMapping("/grants/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Transactional
    void revoke(Principal actor, @PathVariable long id) {
        authorize(actor);
        List<String> owners =
                jdbc.queryForList(
                        "SELECT username FROM access_grant WHERE id=? FOR UPDATE",
                        String.class,
                        id);
        if (owners.isEmpty()) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "授权不存在");
        protectSelf(actor, owners.getFirst());
        jdbc.update("DELETE FROM access_grant WHERE id=?", id);
        audit.record(actor.getName(), "GRANT_REVOKED", "ACCOUNT", owners.getFirst(), "grant=" + id);
    }

    private static void protectSelf(Principal actor, String target) {
        if (actor.getName().equals(target))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN, "本人授权须由另一名管理员维护");
    }

    private boolean exists(String sql, Object... params) {
        return Boolean.TRUE.equals(jdbc.queryForObject(sql, Boolean.class, params));
    }

    private static ResponseStatusException bad(String why) {
        return new ResponseStatusException(HttpStatus.BAD_REQUEST, why);
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String, String>> error(ResponseStatusException e) {
        return ResponseEntity.status(e.getStatusCode()).body(Map.of("message", e.getReason()));
    }
}
