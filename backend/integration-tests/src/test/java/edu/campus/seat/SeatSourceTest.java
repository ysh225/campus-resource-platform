package edu.campus.seat;

import static org.assertj.core.api.Assertions.assertThat;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.time.LocalDate;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class SeatSourceTest {
    @Autowired SeatSourceController sources;
    @Autowired JdbcTemplate db;

    @Test
    void lookupHonorsCampusMidnightAndRoomGrant() {
        db.update("""
                INSERT INTO seat_room(id,name,open_hour,close_hour)
                VALUES ('source-a','A',8,22),('source-b','B',8,22)
                """);
        db.update("""
                INSERT INTO seat_catalog(id,room_id,label,outlet)
                VALUES ('source-a-1','source-a','1','NONE'),('source-b-1','source-b','1','NONE')
                """);
        db.update("INSERT INTO identity_account VALUES ('source-ops','运营','CS','STAFF','unused')");
        db.update("""
                INSERT INTO access_grant(username,role_name,scope,scope_value)
                VALUES ('source-ops','运营查看','ROOM','source-a')
                """);
        UUID ticket = UUID.randomUUID();
        db.update("""
                INSERT INTO seat_repair_block(ticket_id,room_id,blocked_at,released_at)
                VALUES (?,'source-a','2030-01-07T15:00Z','2030-01-07T16:00Z')
                """, ticket);
        var day = LocalDate.of(2030, 1, 7);
        var records = sources.sources(() -> "source-ops", "source-a-1", day);
        assertThat(records).singleElement().satisfies(r -> {
            assertThat(r.source()).isEqualTo("M3");
            assertThat(r.sourceId()).isEqualTo(ticket);
            assertThat(r.action()).isEqualTo("RELEASED");
        });
        assertThat(sources.sources(() -> "source-ops", "source-a-1", day.plusDays(1))).isEmpty();
        var outside = assertThrows(ResponseStatusException.class,
                () -> sources.sources(() -> "source-ops", "source-b-1", day));
        assertThat(outside.getStatusCode()).isEqualTo(HttpStatus.NOT_FOUND);
    }
}
