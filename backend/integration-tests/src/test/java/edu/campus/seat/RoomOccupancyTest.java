package edu.campus.seat;

import static org.junit.jupiter.api.Assertions.*;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.context.annotation.Import;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.time.LocalDate;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

@SpringBootTest
@ActiveProfiles("test")
@Import(SeatServiceTest.ClockConfig.class)
class RoomOccupancyTest {
    private static final LocalDate DAY = LocalDate.of(2030, 4, 23);
    private static final Instant START = Instant.parse("2030-04-23T01:00:00Z");
    private static final Instant END = START.plusSeconds(3600);
    private final String room = "hold-" + UUID.randomUUID();
    private final String seat = room + "-a";
    @Autowired RoomOccupancy occupancy;
    @Autowired SeatCommands commands;
    @Autowired SeatService seats;
    @Autowired SeatMaintenance admin;
    @Autowired TransactionTemplate tx;
    @Autowired JdbcTemplate db;
    @Autowired SeatServiceTest.MovableClock clock;

    @BeforeEach
    void prepare() {
        clock.moveTo(START);
        db.update(
                """
INSERT INTO identity_account(username,display_name,department,role,password_hash)
VALUES ('hold-student','学生','CS','STUDENT','disabled'), ('hold-manager','管理员','CS','ROOM_ADMIN','disabled')
ON CONFLICT DO NOTHING
""");
        db.update(
                "INSERT INTO seat_room(id,name,open_hour,close_hour) VALUES (?,?,8,22)",
                room,
                "整室验证");
        db.update(
                "INSERT INTO seat_catalog(id,room_id,label,outlet) VALUES (?,?,'甲','FIXED')",
                seat,
                room);
        db.update("INSERT INTO seat_room_manager VALUES (?, 'hold-manager')", room);
    }

    @AfterEach
    void clean() {
        db.update(
                "DELETE FROM seat_reservation WHERE seat_id IN (SELECT id FROM seat_catalog WHERE"
                    + " room_id=?)",
                room);
        db.update("DELETE FROM seat_room_hold WHERE room_id=?", room);
        db.update("DELETE FROM seat_repair_block WHERE room_id=?", room);
        db.update("DELETE FROM seat_catalog WHERE room_id=?", room);
        db.update("DELETE FROM seat_room_manager WHERE room_id=?", room);
        db.update("DELETE FROM seat_room WHERE id=?", room);
    }

    @Test
    void holdsCoverEverySeatAndReleaseOnlyTheirOwnInterval() {
        UUID first = UUID.randomUUID();
        UUID adjacent = UUID.randomUUID();
        tx.executeWithoutResult(t -> occupancy.occupy(room, first, START, END));
        tx.executeWithoutResult(t -> occupancy.occupy(room, first, START, END));
        assertEquals(
                1,
                db.queryForObject(
                        "SELECT count(*) FROM seat_room_hold WHERE room_id=?",
                        Integer.class,
                        room));
        conflict(
                () ->
                        tx.executeWithoutResult(
                                t -> occupancy.occupy(room, UUID.randomUUID(), START, END)));
        admin.saveSeat(
                "hold-manager",
                room,
                room + "-b",
                new SeatMaintenance.Seat(room + "-b", "乙", "RAIL", true, false),
                true);
        assertTrue(seats.search("hold-student", DAY, 9, 10, room, null).isEmpty());
        conflict(() -> seats.book("hold-student", room + "-b", DAY, 9, 10));
        assertEquals(2, seats.search("hold-student", DAY, 10, 11, room, null).size());
        tx.executeWithoutResult(t -> occupancy.occupy(room, adjacent, END, END.plusSeconds(3600)));
        tx.executeWithoutResult(t -> occupancy.release(room, UUID.randomUUID()));
        assertTrue(seats.search("hold-student", DAY, 9, 11, room, null).isEmpty());
        conflict(() -> admin.retireRoom("hold-manager", room));
        var narrowed =
                new SeatMaintenance.Room(
                        room, "整室验证", null, 10, 22, List.of(1, 2, 3, 4, 5, 6, 7), true, false, null, null, null);
        conflict(() -> admin.saveRoom("hold-manager", room, narrowed, false));
        tx.executeWithoutResult(t -> occupancy.release(room, first));
        tx.executeWithoutResult(t -> occupancy.release(room, first));
        assertEquals(2, seats.search("hold-student", DAY, 9, 10, room, null).size());
        assertTrue(seats.search("hold-student", DAY, 10, 11, room, null).isEmpty());
        assertEquals(
                1,
                db.queryForObject(
                        "SELECT count(*) FROM seat_room_hold WHERE application_id=? AND released_at"
                            + " IS NOT NULL",
                        Integer.class,
                        first));
    }

    @Test
    void retriesReplaySuccessAndRejectionEvenWhenEligibilityChanges() {
        Instant deadline = START.plusSeconds(600);
        Instant from = START.plusSeconds(3600);
        Instant to = from.plusSeconds(3600);
        UUID a = UUID.randomUUID(), firstAttempt = UUID.randomUUID();
        UUID b = UUID.randomUUID(), conflictingAttempt = UUID.randomUUID();
        commands.occupy(room,a,from,to,"CS","JS-000001",deadline,firstAttempt);
        conflict(() -> commands.occupy(room,b,from,to,"CS","JS-000002",deadline,conflictingAttempt));
        clock.moveTo(deadline);
        commands.occupy(room,a,from,to,"CS","JS-000001",deadline,firstAttempt);
        commands.release(room,a);
        clock.moveTo(START);
        conflict(() -> commands.occupy(room,b,from,to,"CS","JS-000002",deadline,conflictingAttempt));
        commands.occupy(room,b,from,to,"CS","JS-000002",deadline,UUID.randomUUID());
        assertEquals(1, db.queryForObject("SELECT count(*) FROM seat_room_hold WHERE room_id=? AND released_at IS NULL",
                Integer.class,room));
    }

    @Test
    void releaseArrivingBeforeItsCommandFencesLateOccupancyAndRepairs() {
        UUID a = UUID.randomUUID(), ticket = UUID.randomUUID();
        commands.release(room,a);
        Instant future = START.plusSeconds(3600);
        conflict(() -> commands.occupy(room,a,future,future.plusSeconds(3600),"CS","JS-000003",
                START.plusSeconds(300),UUID.randomUUID()));
        commands.releaseRepair(room,ticket,"tech1");
        assertEquals(List.of(),commands.startRepair(room,ticket,"tech1","BX-000001"));
        assertEquals(0, db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE ticket_id=?",Integer.class,ticket));
    }

    @Test
    void eachRepairReplaysTheApprovedApplicationsThatWereAffectedAtItsStart() {
        UUID app = UUID.randomUUID(), ticket = UUID.randomUUID();
        Instant future = START.plusSeconds(3600);
        commands.occupy(room,app,future,future.plusSeconds(3600),"CS","JS-000004",
                START.plusSeconds(300),UUID.randomUUID());
        assertEquals(List.of(app),commands.startRepair(room,ticket,"tech1","BX-000002"));
        commands.release(room,app);
        clock.moveTo(future.plusSeconds(7200));
        assertEquals(List.of(app),commands.startRepair(room,ticket,"tech1","BX-000002"));
        assertEquals("BX-000002",db.queryForObject("SELECT reference FROM seat_repair_block WHERE ticket_id=?",String.class,ticket));
        commands.releaseRepair(room,ticket,"tech1");
    }

    @Test
    void racingIndividualAndWholeRoomClaimHasExactlyOneWinner() throws Exception {
        var ready = new CyclicBarrier(2);
        try (var pool = Executors.newFixedThreadPool(2)) {
            var individual =
                    pool.submit(
                            () -> claim(ready, () -> seats.book("hold-student", seat, DAY, 9, 10)));
            var wholeRoom =
                    pool.submit(
                            () ->
                                    claim(
                                            ready,
                                            () ->
                                                    tx.executeWithoutResult(
                                                            t ->
                                                                    occupancy.occupy(
                                                                            room,
                                                                            UUID.randomUUID(),
                                                                            START,
                                                                            END))));
            assertNotEquals(
                    individual.get(10, TimeUnit.SECONDS), wholeRoom.get(10, TimeUnit.SECONDS));
        }
        assertEquals(
                1,
                db.queryForObject(
                        """
SELECT (SELECT count(*) FROM seat_room_hold WHERE room_id=? AND released_at IS NULL)
       + (SELECT count(*) FROM seat_reservation WHERE seat_id=?)
""",
                        Integer.class,
                        room,
                        seat));
    }

    private static boolean claim(CyclicBarrier ready, Runnable operation) throws Exception {
        ready.await(5, TimeUnit.SECONDS);
        try {
            operation.run();
            return true;
        } catch (ResponseStatusException e) {
            assertEquals(HttpStatus.CONFLICT, e.getStatusCode());
            return false;
        }
    }

    private static void conflict(Runnable action) {
        assertEquals(
                HttpStatus.CONFLICT,
                assertThrows(ResponseStatusException.class, action::run).getStatusCode());
    }
}
