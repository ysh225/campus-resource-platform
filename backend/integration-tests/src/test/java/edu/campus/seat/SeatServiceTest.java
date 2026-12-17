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
    @Autowired SeatDeadlines deadlines;
    @Autowired SeatMaintenance maintenance;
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
    void currentHourCanBeBookedAndCheckedInFromCreationTime() {
        Instant now = START.plusSeconds(4 * 3600 + 32 * 60);
        clock.moveTo(now);
        assertTrue(seats.time().canBookCurrentHour());
        denied(HttpStatus.BAD_REQUEST, () -> seats.search("test-s1",DAY,12,14,"test-cs",null));
        denied(HttpStatus.BAD_REQUEST, () -> seats.book("test-s1","test-cs-A",DAY,12,14));
        assertEquals(1, seats.search("test-s1",DAY,13,14,"test-cs",null).size());
        var booking = seats.book("test-s1","test-cs-A",DAY,13,14);
        assertEquals(now.plusSeconds(900), booking.checkInDeadline());
        denied(HttpStatus.CONFLICT, () -> seats.book("test-s2","test-cs-A",DAY,13,14));
        clock.moveTo(now.plusSeconds(599));
        deadlines.processDue();
        assertEquals(0, messageCount(booking));
        clock.moveTo(now.plusSeconds(600));
        deadlines.processDue();
        deadlines.processDue();
        assertEquals(1, messageCount(booking));
        clock.moveTo(now.plusSeconds(899));
        var code = seats.displayCode("test-room","test-cs").code();
        assertEquals("CHECKED_IN", seats.checkIn("test-s1",booking.id(),code).status());
    }

    @Test
    void currentHourRebookingGetsItsOwnWindowCappedByTheEnd() {
        Instant now = START.plusSeconds(4 * 3600 + 32 * 60);
        clock.moveTo(now);
        var original = seats.book("test-s1","test-cs-A",DAY,13,14);
        clock.moveTo(now.plusSeconds(900));
        denied(HttpStatus.CONFLICT, () -> seats.checkIn("test-s1",original.id(),"BAD"));
        deadlines.processDue();
        assertEquals("MISSED", seats.history("test-s1").getFirst().status());
        Instant end = START.plusSeconds(5 * 3600);
        clock.moveTo(end.minusSeconds(1));
        var retry = seats.book("test-s1",original.seatId(),DAY,13,14);
        assertEquals(end, retry.checkInDeadline());
        deadlines.processDue();
        assertEquals(0, messageCount(retry));
        clock.moveTo(end);
        denied(HttpStatus.CONFLICT, () -> seats.checkIn("test-s1",retry.id(),"BAD"));
        denied(HttpStatus.BAD_REQUEST, () -> seats.book("test-s2","test-lib-A",DAY,13,14));
        deadlines.processDue();
        deadlines.processDue();
        assertEquals(1, messageCount(retry));
        assertTrue(seats.history("test-s1").stream().allMatch(record -> record.status().equals("MISSED")));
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

    @Test
    void threeDeadlinesQueueOnceAndReleaseOnlyTheNoShow() {
        var absent=seats.book("test-s1","test-cs-A",DAY,10,13);
        var present=seats.book("test-s2","test-lib-A",DAY,10,13);
        jdbc.update("INSERT INTO seat_room_manager VALUES ('test-lib','test-room') ON CONFLICT DO NOTHING");
        var code=seats.displayCode("test-room","test-lib").code();
        clock.moveTo(START.plusSeconds(44*60+59));
        deadlines.processDue();
        assertEquals(0,messageCount(absent));
        clock.moveTo(START.plusSeconds(45*60));
        deadlines.processDue(); deadlines.processDue();
        assertEquals(1,messageCount(absent));
        clock.moveTo(START.plusSeconds(60*60));
        seats.checkIn("test-s2",present.id(),code);
        clock.moveTo(START.plusSeconds(70*60));
        deadlines.processDue();
        assertEquals(2,messageCount(absent));
        clock.moveTo(START.plusSeconds(75*60));
        deadlines.processDue(); deadlines.processDue();
        assertEquals(3,messageCount(absent));
        assertEquals(1,messageCount(present));
        assertEquals("MISSED",seats.history("test-s1").getFirst().status());
        assertEquals("CHECKED_IN",seats.history("test-s2").getFirst().status());
        denied(HttpStatus.CONFLICT,()->seats.checkIn("test-s1",absent.id(),"BAD"));
        assertEquals("test-cs-A",seats.book("test-s1","test-cs-A",DAY,11,12).seatId());
        assertEquals(1,jdbc.queryForObject("SELECT count(*) FROM audit_event WHERE action='NO_SHOW' AND resource_id=?",Integer.class,absent.id().toString()));
        jdbc.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES ('test-room','运营查看','ROOM','test-cs') ON CONFLICT DO NOTHING");
        var counts=maintenance.stats("test-room",DAY,"test-cs").getFirst();
        assertEquals(2,counts.reservations());
        assertEquals(1,counts.violations());
        assertEquals(0,counts.checkedIn());
        denied(HttpStatus.FORBIDDEN,()->maintenance.stats("test-room",DAY,"test-lib"));
    }

    @Test
    void checkInRacingDeadlineAtCutoffLeavesExactlyOneViolation() throws Exception {
        var booking=seats.book("test-s1","test-cs-A",DAY,9,10);
        var code=seats.displayCode("test-room","test-cs").code();
        clock.moveTo(START.plusSeconds(15*60));
        CyclicBarrier ready=new CyclicBarrier(2);
        try(var pool=Executors.newFixedThreadPool(2)) {
            var checkIn=pool.submit(()->{
                ready.await(5,TimeUnit.SECONDS);
                denied(HttpStatus.CONFLICT,()->seats.checkIn("test-s1",booking.id(),code));
                return true;
            });
            var expiry=pool.submit(()->{
                ready.await(5,TimeUnit.SECONDS);
                return deadlines.processDue();
            });
            assertTrue(checkIn.get(10,TimeUnit.SECONDS));
            assertTrue(expiry.get(10,TimeUnit.SECONDS)>=1);
        }
        deadlines.processDue();
        assertEquals("MISSED",seats.history("test-s1").getFirst().status());
        assertEquals(1,messageCount(booking));
        assertEquals(1,jdbc.queryForObject("SELECT count(*) FROM audit_event WHERE resource_id=? AND action='NO_SHOW'",
            Integer.class,booking.id().toString()));
    }

    private int messageCount(SeatService.Reservation booking) {
        return jdbc.queryForObject("SELECT count(*) FROM notification_outbox WHERE business_key LIKE ?",
            Integer.class,"M1:"+booking.id()+":%");
    }

    @Test
    void scopeManagedCatalogOpeningDaysAndBookingLimitTakeEffectOnDirectWrite() {
        String id="catalog-"+java.util.UUID.randomUUID().toString().substring(0,8);
        jdbc.update("INSERT INTO access_role(name) VALUES ('seat-suite-catalog') ON CONFLICT DO NOTHING");
        jdbc.update("INSERT INTO access_role_permission VALUES ('seat-suite-catalog','ROOM_MANAGE') ON CONFLICT DO NOTHING");
        jdbc.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES ('test-room','seat-suite-catalog','DEPARTMENT','CS') ON CONFLICT DO NOTHING");
        jdbc.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES ('test-room','系统管理员','ALL','') ON CONFLICT DO NOTHING");
        var room=new SeatMaintenance.Room(id,"系馆","CS",8,18,List.of(DAY.getDayOfWeek().getValue()),true,false,"系馆",1,id);
        maintenance.saveRoom("test-room",id,room,true);
        maintenance.saveSeat("test-room",id,id+"-seat",new SeatMaintenance.Seat(id+"-seat","窗边","FIXED",true,false),true);
        assertEquals(1,seats.search("test-s1",DAY,11,12,id,"FIXED").size());
        assertTrue(seats.search("test-s1",DAY.plusDays(1),11,12,id,"FIXED").isEmpty());
        denied(HttpStatus.CONFLICT,()->seats.book("test-s1",id+"-seat",DAY.plusDays(1),11,12));
        denied(HttpStatus.FORBIDDEN,()->seats.book("test-art",id+"-seat",DAY,11,12));
        denied(HttpStatus.FORBIDDEN,()->maintenance.catalog("test-s1",id));
        int previous=seats.maxHours();
        try {
            maintenance.changeLimit("test-room",new SeatMaintenance.Settings(1));
            denied(HttpStatus.BAD_REQUEST,()->seats.book("test-s1",id+"-seat",DAY,11,13));
            var booked=seats.book("test-s1",id+"-seat",DAY,11,12);
            denied(HttpStatus.CONFLICT,()->maintenance.retireSeat("test-room",id,id+"-seat"));
            clock.moveTo(START.plusSeconds(4*3600));
            maintenance.retireSeat("test-room",id,id+"-seat");
            maintenance.retireRoom("test-room",id);
            assertTrue(seats.rooms("test-s1").stream().noneMatch(r->r.id().equals(id)));
            assertEquals(booked,seats.history("test-s1").stream().filter(b->b.id().equals(booked.id())).findFirst().orElseThrow());
        } finally {
            maintenance.changeLimit("test-room",new SeatMaintenance.Settings(previous));
            jdbc.update("DELETE FROM seat_reservation WHERE seat_id=?",id+"-seat");
            jdbc.update("DELETE FROM seat_catalog WHERE id=?",id+"-seat");
            jdbc.update("DELETE FROM seat_room WHERE id=?",id);
            jdbc.update("DELETE FROM access_grant WHERE username='test-room' AND role_name IN('seat-suite-catalog','系统管理员')");
        }
    }

    @Test
    @org.springframework.transaction.annotation.Transactional
    void buildingFilterKeepsRoomScopeAndAddressesSurviveLegacyEdits() {
        jdbc.update("INSERT INTO access_grant(username,role_name,scope,scope_value)"
                + " VALUES ('test-room','系统管理员','ALL','') ON CONFLICT DO NOTHING");
        String building = "地址测试楼";
        var room = new SeatMaintenance.Room("address-test", "自习室", "CS", 8, 22,
                List.of(1,2,3,4,5,6,7), true, false, " 地址测试楼 ", 2, " b102 ");
        var saved = maintenance.saveRoom("test-room", room.id(), room, true);
        assertEquals(building, saved.building());
        assertEquals(2, saved.floor());
        assertEquals("B102", saved.roomNumber());
        maintenance.saveSeat("test-room", room.id(), "address-test-01",
                new SeatMaintenance.Seat("address-test-01", "01", "FIXED", true, false), true);
        var legacyEdit = new SeatMaintenance.Room(room.id(), "改名自习室", "CS", 8, 22,
                room.weekdays(), true, false, null, null, null);
        assertEquals("B102", maintenance.saveRoom("test-room", room.id(), legacyEdit, false).roomNumber());

        var result = seats.search("test-s1", DAY, 11, 12, null, "FIXED", building);
        assertEquals(1, result.size());
        assertEquals("B102", result.getFirst().roomNumber());
        assertTrue(seats.search("test-art", DAY, 11, 12, null, "FIXED", building).isEmpty());
        assertTrue(seats.search("test-s1", DAY, 11, 12, null, "FIXED", "别的教学楼").isEmpty());
        assertEquals(building, seats.book("test-s1", "address-test-01", DAY, 11, 12).building());
        assertEquals(building, seats.history("test-s1").getFirst().building());
        assertEquals(building, seats.displayCode("test-room", room.id()).building());
        var duplicate = new SeatMaintenance.Room("address-test-dup", "另一教室", null, 8, 22,
                room.weekdays(), true, false, building, 2, "B102");
        denied(HttpStatus.CONFLICT, () -> maintenance.saveRoom("test-room", duplicate.id(), duplicate, true));
    }

    @Test
    @org.springframework.transaction.annotation.Transactional
    void newRoomsRequireAnAddressAndUpdatesRejectPartialAddresses() {
        jdbc.update("INSERT INTO access_grant(username,role_name,scope,scope_value)"
                + " VALUES ('test-room','系统管理员','ALL','') ON CONFLICT DO NOTHING");
        var absent = new SeatMaintenance.Room("address-test-absent", "自习室", null, 8, 22,
                List.of(1,2,3,4,5,6,7), true, false, null, null, null);
        denied(HttpStatus.BAD_REQUEST, () -> maintenance.saveRoom("test-room", absent.id(), absent, true));
        var bad = new SeatMaintenance.Room("test-cs", "实验区", "CS", 8, 22,
                List.of(1,2,3,4,5,6,7), true, false, "信息楼", null, "301");
        denied(HttpStatus.BAD_REQUEST, () -> maintenance.saveRoom("test-room", bad.id(), bad, false));
    }

    private void denied(HttpStatus expected, Runnable operation) {
        assertEquals(expected, assertThrows(ResponseStatusException.class,operation::run).getStatusCode());
    }
}
