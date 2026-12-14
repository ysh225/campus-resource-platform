package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doThrow;

import edu.campus.transport.InternalServiceFailure;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

@SpringBootTest
@ActiveProfiles("test")
class RepairOrderSynchronizationTest {
    @Autowired RepairOrders orders;
    @Autowired JdbcTemplate db;
    @MockitoSpyBean RepairCommands commands;

    private final List<UUID> tickets = new ArrayList<>();
    private final List<String> rooms = new ArrayList<>();
    private final List<String> users = new ArrayList<>();
    private String room, reporter, dispatcher, tech;

    @BeforeEach
    void setup() {
        String suffix = UUID.randomUUID().toString().substring(0, 8);
        room = "sync-room-" + suffix;
        reporter = account("sync-reporter-" + suffix);
        dispatcher = account("sync-dispatcher-" + suffix);
        tech = account("sync-tech-" + suffix);
        db.update("INSERT INTO seat_room(id,name,department,open_hour,close_hour) VALUES (?,?,'CS',8,22)",
                room, room);
        rooms.add(room);
        grant(dispatcher, "物业调度");
        grant(tech, "维修人员");
    }

    @AfterEach
    void cleanup() {
        for (UUID ticket : tickets) {
            db.update("DELETE FROM notification_outbox WHERE business_key LIKE ? OR business_key LIKE ?",
                    "repair:" + ticket + ":%", "M3:" + ticket + ":%");
            db.update("DELETE FROM repair_command WHERE order_id=?", ticket);
            db.update("DELETE FROM repair_step WHERE order_id=?", ticket);
            db.update("DELETE FROM seat_repair_affected_application WHERE ticket_id=?", ticket);
            db.update("DELETE FROM seat_repair_block WHERE ticket_id=?", ticket);
            db.update("DELETE FROM seat_cancelled_source WHERE kind='REPAIR' AND source_id=?", ticket);
            db.update("DELETE FROM repair_order WHERE id=?", ticket);
        }
        for (String room : rooms) {
            db.update("DELETE FROM access_grant WHERE scope='ROOM' AND scope_value=?", room);
            db.update("DELETE FROM seat_room WHERE id=?", room);
        }
        for (String user : users) db.update("DELETE FROM identity_account WHERE username=?", user);
    }

    @Test
    void startSyncFailureConvergesWhenTheAuthoritativeCommandAlreadySucceeded() {
        UUID ticket = assigned();
        orders.start(tech, ticket);
        long token = token(ticket, "START");
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.START);
        doThrow(new RepairCommands.DeliveryFailure(
                key, 1, token, Instant.now(),
                new InternalServiceFailure(
                        HttpStatus.SERVICE_UNAVAILABLE, "M1_UNAVAILABLE", "late", true, null)))
                .when(commands).deliverSeat(any(RepairCommands.Key.class));

        var view = orders.start(tech, ticket);
        assertThat(view.status()).isEqualTo(RepairOrders.State.IN_PROGRESS);
        assertThat(view.command().status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
    }

    @Test
    void acceptSyncFailureConvergesWhenTheAuthoritativeCommandAlreadySucceeded() {
        UUID ticket = assigned();
        orders.start(tech, ticket);
        orders.complete(tech, ticket, "done");
        orders.accept(reporter, ticket, 5, "ok");
        long token = token(ticket, "ACCEPT");
        var key = new RepairCommands.Key(ticket, RepairCommands.Operation.ACCEPT);
        doThrow(new RepairCommands.DeliveryFailure(
                key, 1, token, Instant.now(),
                new InternalServiceFailure(
                        HttpStatus.SERVICE_UNAVAILABLE, "M1_UNAVAILABLE", "late", true, null)))
                .when(commands).deliverSeat(any(RepairCommands.Key.class));

        var view = orders.accept(reporter, ticket, 5, "ok");
        assertThat(view.status()).isEqualTo(RepairOrders.State.CLOSED);
        assertThat(view.command().status()).isEqualTo(RepairCommandStatus.SUCCEEDED);
    }

    private long token(UUID ticket, String operation) {
        return db.queryForObject("""
                SELECT fencing_token FROM repair_command WHERE order_id=? AND operation=?
                """, Long.class, ticket, operation);
    }

    private UUID assigned() {
        UUID ticket = orders.report(reporter, room, "sync race").id();
        tickets.add(ticket);
        orders.assign(dispatcher, ticket, tech);
        return ticket;
    }

    private void grant(String user, String role) {
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,?,'ROOM',?)",
                user, role, room);
    }

    private String account(String username) {
        db.update("INSERT INTO identity_account VALUES (?,?,?,'STAFF','disabled')", username, username, "CS");
        users.add(username);
        return username;
    }
}
