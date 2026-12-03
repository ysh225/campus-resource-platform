package edu.campus.seat;

import java.time.Clock;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.web.server.ResponseStatusException;

import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.csrf;
import static org.springframework.security.test.web.servlet.request.SecurityMockMvcRequestPostProcessors.user;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("test")
class SeatServiceTest {
    private static final LocalDate DAY = LocalDate.of(2030, 4, 23);
    private static final Instant START = Instant.parse("2030-04-23T01:00:00Z");

    static class MovableClock extends Clock {
        private final AtomicReference<Instant> now = new AtomicReference<>(START);

        void moveTo(Instant instant) { now.set(instant); }
        @Override public Instant instant() { return now.get(); }
        @Override public ZoneId getZone() { return SeatTime.CAMPUS_ZONE; }
        @Override public Clock withZone(ZoneId zone) { return Clock.fixed(instant(), zone); }
    }

    @TestConfiguration
    static class ClockConfig {
        @Bean @Primary MovableClock testClock() { return new MovableClock(); }
    }

    @Autowired SeatService seats;
    @Autowired MockMvc mvc;
    @Autowired JdbcTemplate jdbc;
    @Autowired MovableClock clock;

    @BeforeEach
    void prepare() {
        clock.moveTo(START);
        jdbc.update("DELETE FROM seat_reservation WHERE seat_id IN ('test-cs-A','test-lib-A')");
        jdbc.update("DELETE FROM seat_room_code WHERE room_id IN ('test-cs','test-lib')");
        jdbc.update("""
            INSERT INTO identity_account(username,display_name,department,role,password_hash)
            VALUES ('test-s1','一','CS','STUDENT','disabled'),
                   ('test-s2','二','CS','STUDENT','disabled'),
                   ('test-art','三','ART','STUDENT','disabled'),
                   ('test-room','管理员','CS','ROOM_ADMIN','disabled')
            ON CONFLICT DO NOTHING
            """);
        jdbc.update("""
            INSERT INTO seat_room(id,name,department,open_hour,close_hour)
            VALUES ('test-cs','实验区','CS',8,22), ('test-lib','阅览区',NULL,8,22) ON CONFLICT DO NOTHING
            """);
        jdbc.update("""
            INSERT INTO seat_catalog(id,room_id,label,outlet)
            VALUES ('test-cs-A','test-cs','A','RAIL'), ('test-lib-A','test-lib','A','FIXED')
            ON CONFLICT DO NOTHING
            """);
        jdbc.update("INSERT INTO seat_room_manager VALUES ('test-cs','test-room') ON CONFLICT DO NOTHING");
        jdbc.update("DELETE FROM seat_room_manager WHERE room_id='test-lib' AND username='test-room'");
    }

    @Test
    void fractionalHourInJsonIsRejectedInsteadOfTruncated() throws Exception {
        mvc.perform(post("/api/reservations").with(user("test-s1")).with(csrf())
                .contentType("application/json")
                .content("""
                    {"seatId":"test-cs-A","date":"2030-04-23","startHour":9.5,"endHour":10}
                    """))
            .andExpect(status().isBadRequest());
        assertTrue(seats.history("test-s1").isEmpty());
    }

    @Test
    void searchAndDirectBookingRespectDepartmentOutletAndHours() {
        assertTrue(seats.rooms("test-art").stream().noneMatch(r -> r.id().equals("test-cs")));
        assertTrue(seats.search("test-art",DAY,9,10,"test-cs",null).isEmpty());
        assertTrue(seats.search("test-art",DAY,9,10,"test-lib","RAIL").isEmpty());
        assertEquals("test-lib-A", seats.search("test-art",DAY,9,10,"test-lib","FIXED").getFirst().id());
        denied(HttpStatus.FORBIDDEN, () -> seats.book("test-art","test-cs-A",DAY,9,10));
        denied(HttpStatus.BAD_REQUEST, () -> seats.book("test-s1","test-cs-A",DAY,9,14));
        denied(HttpStatus.BAD_REQUEST, () -> seats.book("test-s1","test-cs-A",DAY,8,9));
        denied(HttpStatus.CONFLICT, () -> seats.book("test-s1","test-cs-A",DAY,21,23));
        var booking = seats.book("test-s1","test-cs-A",DAY,9,13);
        assertEquals("RESERVED", booking.status());
        assertTrue(seats.search("test-s2",DAY,12,13,"test-cs",null).isEmpty());
        assertEquals(1, seats.search("test-s2",DAY,13,14,"test-cs",null).size());
        assertTrue(seats.history("test-s2").isEmpty());
        assertEquals(booking,seats.history("test-s1").getFirst());
        denied(HttpStatus.FORBIDDEN, () -> seats.history("test-room"));
    }

    @Test
    void twoTransactionsCompeteForSameSeatAndAdjacentBookingRemainsPossible() throws Exception {
        CyclicBarrier ready = new CyclicBarrier(2);
        try (var pool = Executors.newFixedThreadPool(2)) {
            java.util.ArrayList<Future<String>> responses = new java.util.ArrayList<>();
            for (String owner : List.of("test-s1","test-s2")) {
                responses.add(pool.submit(() -> {
                    ready.await(5,TimeUnit.SECONDS);
                    try {
                        return seats.book(owner,"test-cs-A",DAY,9,10).status();
                    } catch (ResponseStatusException ex) {
                        return Integer.toString(ex.getStatusCode().value());
                    }
                }));
            }
            assertEquals(Set.of("RESERVED","409"), Set.of(responses.get(0).get(10,TimeUnit.SECONDS),
                                                           responses.get(1).get(10,TimeUnit.SECONDS)));
        }
        assertEquals(1,jdbc.queryForObject("SELECT count(*) FROM seat_reservation WHERE seat_id='test-cs-A'",Integer.class));
        assertEquals("RESERVED",seats.book("test-s2","test-cs-A",DAY,10,11).status());
    }

    @Test
    void checkInRequiresOwnReservationTodaysRoomCodeAndHalfOpenWindow() {
        var booking = seats.book("test-s1","test-cs-A",DAY,10,11);
        denied(HttpStatus.FORBIDDEN, () -> seats.displayCode("test-s1","test-cs"));
        denied(HttpStatus.FORBIDDEN, () -> seats.displayCode("test-room","test-lib"));
        var code = seats.displayCode("test-room","test-cs").code();
        assertEquals(code,seats.displayCode("test-room","test-cs").code());
        denied(HttpStatus.NOT_FOUND, () -> seats.checkIn("test-s2",booking.id(),code));
        denied(HttpStatus.CONFLICT, () -> seats.checkIn("test-s1",booking.id(),code));
        clock.moveTo(START.plusSeconds(3600));
        denied(HttpStatus.BAD_REQUEST, () -> seats.checkIn("test-s1",booking.id(),"invalid"));
        assertEquals("CHECKED_IN",seats.checkIn("test-s1",booking.id(),code).status());
        var original=jdbc.queryForMap("SELECT checked_in_at FROM seat_reservation WHERE id=?",booking.id());
        clock.moveTo(START.plusSeconds(4000));
        assertEquals("CHECKED_IN",seats.checkIn("test-s1",booking.id(),code).status());
        assertEquals(original,jdbc.queryForMap("SELECT checked_in_at FROM seat_reservation WHERE id=?",booking.id()));
        var late = seats.book("test-s2","test-cs-A",DAY,11,12);
        clock.moveTo(START.plusSeconds(2*3600 + 15*60));
        denied(HttpStatus.CONFLICT, () -> seats.checkIn("test-s2",late.id(),code));
        assertEquals("RESERVED",seats.history("test-s2").getFirst().status());
    }

    @Test
    void priorDayAndOtherRoomCodesCannotBeReplayed() {
        jdbc.update("INSERT INTO seat_room_manager VALUES ('test-lib','test-room') ON CONFLICT DO NOTHING");
        String old = seats.displayCode("test-room","test-cs").code();
        clock.moveTo(START.plusSeconds(86400));
        String other = seats.displayCode("test-room","test-lib").code();
        var b = seats.book("test-s1","test-cs-A",DAY.plusDays(1),9,10);
        String current = seats.displayCode("test-room","test-cs").code();
        assertNotEquals(old,current);
        assertNotEquals(other,current);
        denied(HttpStatus.BAD_REQUEST, () -> seats.checkIn("test-s1",b.id(),old));
        denied(HttpStatus.BAD_REQUEST, () -> seats.checkIn("test-s1",b.id(),other));
        assertEquals("CHECKED_IN",seats.checkIn("test-s1",b.id(),current).status());
    }

    private void denied(HttpStatus expected, Runnable operation) {
        assertEquals(expected, assertThrows(ResponseStatusException.class,operation::run).getStatusCode());
    }
}
