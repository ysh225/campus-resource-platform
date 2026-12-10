package edu.campus.audit;

import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.user;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.transaction.annotation.Transactional;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
@Transactional
class BusinessReferenceTest {
    @Autowired JdbcTemplate db;
    @Autowired AuditLog audit;
    @Autowired MockMvc mvc;
    @Autowired ObjectMapper json;

    private JsonNode read(String username, String path) throws Exception {
        var reply = mvc.perform(get(path).with(user(username))).andExpect(status().isOk()).andReturn();
        return json.readTree(reply.getResponse().getContentAsString(StandardCharsets.UTF_8));
    }

    @Test void sameNumberFollowsTheBusinessRecordAcrossHistorySourcesAndAudit() throws Exception {
        db.update("""
                INSERT INTO identity_account VALUES ('ref-student','林同学','CS','STUDENT','unused'),
                    ('ref-admin','管理员','CS','STAFF','unused')
                """);
        db.update("""
                INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES
                ('ref-admin','系统管理员','ALL',''),('ref-admin','运营查看','ALL','')
                """);
        db.update("INSERT INTO seat_room(id,name,open_hour,close_hour) VALUES ('ref-room','明德研讨室',8,22)");
        db.update("INSERT INTO seat_catalog(id,room_id,label,outlet) VALUES ('ref-seat','ref-room','01','NONE')");

        UUID repair = UUID.randomUUID(), booking = UUID.randomUUID(), application = UUID.randomUUID();
        db.update("""
                INSERT INTO repair_order(id,room_id,room_name,reporter,description,status,reported_at,deadline)
                VALUES (?,'ref-room','明德研讨室','ref-student','灯具故障','REPORTED','2030-04-23 00:00Z','2030-04-25 00:00Z')
                """, repair);
        db.update("INSERT INTO seat_repair_block(ticket_id,room_id,blocked_at,reference) SELECT id,room_id,reported_at,reference FROM repair_order WHERE id=?", repair);
        db.update("""
                INSERT INTO seat_reservation(id,seat_id,username,starts_at,ends_at,created_at,repair_ticket,repair_cancelled_at)
                VALUES (?,'ref-seat','ref-student','2030-04-23 01:00Z','2030-04-23 02:00Z','2030-04-21 00:00Z',?,'2030-04-23 00:00Z')
                """, booking, repair);
        db.update("""
                INSERT INTO room_application(id,room_id,room_name,applicant,department,starts_at,ends_at,purpose,
                    submitted_at,deadline,status) VALUES (?,'ref-room','明德研讨室','ref-student','CS',
                    '2030-04-23 05:00Z','2030-04-23 06:00Z','小组研讨','2030-04-20 00:00Z','2030-04-21 00:00Z','APPROVED')
                """, application);
        db.update("""
                INSERT INTO seat_room_hold(application_id,room_id,starts_at,ends_at,registered_at,reference)
                SELECT id,room_id,starts_at,ends_at,submitted_at,reference FROM room_application WHERE id=?
                """, application);

        var bookingRow = read("ref-student", "/api/reservations").get(0);
        String zw = bookingRow.get("reference").asText();
        String bx = read("ref-student", "/api/repairs").get(0).get("reference").asText();
        String js = read("ref-student", "/api/room-applications").get(0).get("reference").asText();
        assertTrue(zw.matches("ZW-[0-9]{6,}"));
        assertTrue(bx.matches("BX-[0-9]{6,}"));
        assertTrue(js.matches("JS-[0-9]{6,}"));
        assertEquals(bx, bookingRow.get("repairReference").asText());
        assertEquals(repair.toString(), bookingRow.get("repairTicket").asText());
        var bySource = Map.of("M1", zw, "M2", js, "M3", bx);
        var sources = read("ref-admin", "/api/operations/seat-sources?seatId=ref-seat&date=2030-04-23");
        assertEquals(3, sources.size());
        for (var item : sources)
            assertEquals(bySource.get(item.get("source").asText()), item.get("reference").asText());

        audit.record("ref-student","REPORTED","REPAIR",repair.toString(),"故障上报");
        var row = audit.recent(null, bx).getFirst();
        assertEquals(repair.toString(), row.id());
        assertEquals(bx, row.reference());
        assertEquals("林同学", row.actorName());
        assertEquals(row, audit.recent("REPAIR", repair.toString()).getFirst());
        assertTrue(audit.recent("ROOM_APPLICATION", bx).isEmpty());
        mvc.perform(get("/api/audit").param("id",bx).with(user("ref-student"))).andExpect(status().isForbidden());
        audit.record("ref-admin","UPDATE_SEAT","SEAT","ref-seat","ref-room");
        assertEquals("明德研讨室 · 01", audit.recent("SEAT","ref-seat").getFirst().resourceLabel());
        assertEquals("ZW-1234567", db.queryForObject("SELECT campus_reference('ZW',1234567)",String.class));
    }
}
