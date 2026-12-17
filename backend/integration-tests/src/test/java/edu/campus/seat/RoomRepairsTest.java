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
import java.util.UUID;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

@SpringBootTest
@ActiveProfiles("test")
@Import(SeatServiceTest.ClockConfig.class)
class RoomRepairsTest {
    private static final Instant START = Instant.parse("2030-04-23T01:00:00Z");
    private static final LocalDate DAY = LocalDate.of(2030, 4, 23);
    private static final String STUDENT = "repair-seat-student";
    private static final String MANAGER = "repair-seat-manager";
    private final String room = "repair-" + UUID.randomUUID();
    private final String otherRoom = "repair-other-" + UUID.randomUUID();
    private final String seat = room + "-a";

    @Autowired JdbcTemplate db;
    @Autowired SeatService seats;
    @Autowired RoomRepairs repairs;
    @Autowired SeatMaintenance catalog;
    @Autowired RoomOccupancy occupancy;
    @Autowired SeatDeadlines deadlines;
    @Autowired TransactionTemplate tx;
    @Autowired SeatServiceTest.MovableClock clock;

    @BeforeEach
    void prepare() {
        clock.moveTo(START);
        db.update("""
            INSERT INTO identity_account(username,display_name,department,role,password_hash)
            VALUES (?,'学生','CS','STUDENT','test'), (?,'管理员','CS','ROOM_ADMIN','test')
            ON CONFLICT DO NOTHING
            """, STUDENT, MANAGER);
        db.update("INSERT INTO seat_room(id,name,open_hour,close_hour) VALUES (?,?,8,22)", room, "维修联调");
        db.update("INSERT INTO seat_room(id,name,open_hour,close_hour) VALUES (?,?,8,22)", otherRoom, "其他教室");
        db.update("INSERT INTO seat_catalog(id,room_id,label,outlet) VALUES (?,?,'A','FIXED')", seat, room);
        db.update("INSERT INTO seat_room_manager VALUES (?,?)", room, MANAGER);
        db.update("INSERT INTO access_grant(username,role_name,scope,scope_value) VALUES (?,'运营查看','ROOM',?)",
                MANAGER, room);
    }

    @AfterEach
    void clean() {
        db.update("DELETE FROM seat_reservation WHERE seat_id IN (SELECT id FROM seat_catalog WHERE room_id=?)", room);
        db.update("DELETE FROM seat_room_hold WHERE room_id=?", room);
        db.update("DELETE FROM seat_repair_block WHERE room_id=?", room);
        db.update("DELETE FROM seat_room_code WHERE room_id=?", room);
        db.update("DELETE FROM access_grant WHERE scope='ROOM' AND scope_value=?", room);
        db.update("DELETE FROM seat_room_manager WHERE room_id=?", room);
        db.update("DELETE FROM seat_catalog WHERE room_id=?", room);
        db.update("DELETE FROM seat_room WHERE id=?", otherRoom);
        db.update("DELETE FROM seat_room WHERE id=?", room);
    }

    @Test
    void openingCancelsOnlyPendingUseAndRecordsTheReasonWithoutChargingAbsence() {
        var checked = seats.book(STUDENT, seat, DAY, 9, 10);
        seats.checkIn(STUDENT, checked.id(), seats.displayCode(MANAGER, room).code());
        var pending = seats.book(STUDENT, seat, DAY, 10, 12);
        UUID ticket = UUID.randomUUID();

        start(ticket);
        start(ticket);
        var cancelled = history(pending.id());
        assertEquals("CANCELLED_REPAIR", cancelled.status());
        assertEquals(ticket, cancelled.repairTicket());
        assertEquals("场地维修", cancelled.cancelReason());
        assertEquals("CHECKED_IN", history(checked.id()).status());
        assertEquals("座位预约因场地维修已取消", mailSubject(ticket, pending.id()));
        assertEquals("已签到教室开始维修", mailSubject(ticket, checked.id()));
        assertEquals(2, notificationCount(ticket));
        assertEquals(1, db.queryForObject("""
            SELECT count(*) FROM audit_event WHERE resource_type='REPAIR' AND resource_id=?
                AND action='SEAT_CANCELLED' AND detail LIKE ?
            """, Integer.class, ticket.toString(), "%" + pending.id() + "%"));
        assertEquals("该预约已因场地维修取消", conflict(() -> seats.checkIn(STUDENT, pending.id(), "BAD")).getReason());

        clock.moveTo(START.plusSeconds(4500));
        deadlines.processDue();
        var stats = catalog.stats(MANAGER, DAY, room).getFirst();
        assertEquals(2, stats.reservations());
        assertEquals(1, stats.checkedIn());
        assertEquals(1, stats.cancelled());
        assertEquals(0, stats.violations());
        release(ticket);
        assertEquals("CANCELLED_REPAIR", history(pending.id()).status());
        assertEquals("RESERVED", seats.book(STUDENT, seat, DAY, 11, 12).status());
    }

    @Test
    void repairDuringCurrentHourGracePeriodCancelsWithoutPenalty() {
        clock.moveTo(START.plusSeconds(32 * 60));
        var booking = seats.book(STUDENT, seat, DAY, 9, 10);
        start(UUID.randomUUID());
        clock.moveTo(START.plusSeconds(48 * 60));
        deadlines.processDue();
        assertEquals("CANCELLED_REPAIR", history(booking.id()).status());
        assertEquals(0, catalog.stats(MANAGER, DAY, room).getFirst().violations());
    }

    @Test
    void aRepairAtTheCheckInCutoffDoesNotReclassifyAnExistingNoShow() {
        var expired = seats.book(STUDENT, seat, DAY, 9, 10);
        var future = seats.book(STUDENT, seat, DAY, 10, 11);
        UUID ticket = UUID.randomUUID();
        clock.moveTo(START.plusSeconds(15 * 60));
        start(ticket);
        deadlines.processDue();
        assertEquals("MISSED", history(expired.id()).status());
        assertNull(history(expired.id()).repairTicket());
        assertEquals("CANCELLED_REPAIR", history(future.id()).status());
        assertEquals(1, notificationCount(ticket));
        var stats = catalog.stats(MANAGER, DAY, room).getFirst();
        assertEquals(1, stats.violations());
        assertEquals(2, stats.cancelled());
    }

    @Test
    void twoOrdersReleaseIndependentlyAndTheApprovedIntervalRemainsOccupied() {
        UUID approved = UUID.randomUUID(), first = UUID.randomUUID(), second = UUID.randomUUID();
        var ten = START.plusSeconds(3600);
        var eleven = ten.plusSeconds(3600);
        tx.executeWithoutResult(t -> occupancy.occupy(room, approved, ten, eleven));
        start(first);
        start(second);
        assertTrue(seats.search(STUDENT, DAY, 9, 10, room, null).isEmpty());
        var error = conflict(() -> tx.executeWithoutResult(t -> occupancy.occupy(room, UUID.randomUUID(), START, ten)));
        assertTrue(error.getReason().contains("维修"));
        release(first);
        release(first);
        start(first); // Replaying an old start preserves its completed release.
        assertTrue(conflict(() -> seats.book(STUDENT, seat, DAY, 9, 10)).getReason().contains("维修"));
        assertEquals(1, db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE room_id=? AND released_at IS NULL",
                Integer.class, room));
        release(second);
        assertEquals(1, seats.search(STUDENT, DAY, 9, 10, room, null).size());
        assertTrue(seats.search(STUDENT, DAY, 10, 11, room, null).isEmpty());
        assertTrue(conflict(() -> seats.book(STUDENT, seat, DAY, 10, 11)).getReason().contains("整间教室"));
        assertEquals(1, seats.search(STUDENT, DAY, 11, 12, room, null).size());
        assertEquals(2, db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE room_id=? AND released_at IS NOT NULL",
                Integer.class, room));
    }

    @Test
    void archivedRoomStaysClosedWhenTheWorkOrderReleasesItsRestriction() {
        UUID ticket = UUID.randomUUID();
        start(ticket);
        catalog.retireRoom(MANAGER, room);
        release(ticket);
        assertTrue(seats.search(STUDENT, DAY, 9, 10, room, null).isEmpty());
        assertTrue(conflict(() -> seats.book(STUDENT, seat, DAY, 9, 10)).getReason().contains("停用"));
    }

    @Test
    void aRolledBackWorkOrderLeavesTheReservationAndOutboxUntouched() {
        var booked = seats.book(STUDENT, seat, DAY, 9, 10);
        UUID ticket = UUID.randomUUID();
        tx.executeWithoutResult(t -> {
            repairs.start(room, ticket, MANAGER);
            assertEquals("CANCELLED_REPAIR", history(booked.id()).status());
            t.setRollbackOnly();
        });
        assertEquals("RESERVED", history(booked.id()).status());
        assertEquals(0, notificationCount(ticket));
        assertEquals(0, db.queryForObject("SELECT count(*) FROM seat_repair_block WHERE room_id=?", Integer.class, room));
    }

    @Test
    void aConcurrentCheckInIsEitherPreservedOrCancelledAccordingToTheRoomLock() throws Exception {
        var booked = seats.book(STUDENT, seat, DAY, 9, 10);
        String code = seats.displayCode(MANAGER, room).code();
        UUID ticket = UUID.randomUUID();
        var ready = new CyclicBarrier(2);
        boolean checked;
        try (var pool = Executors.newFixedThreadPool(2)) {
            var checkIn = pool.submit(() -> {
                ready.await(5, TimeUnit.SECONDS);
                try {
                    seats.checkIn(STUDENT, booked.id(), code);
                    return true;
                } catch (ResponseStatusException e) {
                    assertEquals(HttpStatus.CONFLICT, e.getStatusCode());
                    return false;
                }
            });
            var closure = pool.submit(() -> {
                ready.await(5, TimeUnit.SECONDS);
                start(ticket);
                return true;
            });
            checked = checkIn.get(10, TimeUnit.SECONDS);
            assertTrue(closure.get(10, TimeUnit.SECONDS));
        }
        assertEquals(checked ? "CHECKED_IN" : "CANCELLED_REPAIR", history(booked.id()).status());
        assertEquals(checked ? "已签到教室开始维修" : "座位预约因场地维修已取消", mailSubject(ticket, booked.id()));
        assertEquals(1, notificationCount(ticket));
        assertEquals(0, catalog.stats(MANAGER, DAY, room).getFirst().violations());
    }

    @Test
    void receiptReportsTheExactTicketRoomApplicationsAndReleaseFenceWithoutWriting() {
        UUID application = UUID.randomUUID();
        var from = START.plusSeconds(3600);
        tx.executeWithoutResult(t -> occupancy.occupy(room, application, from, from.plusSeconds(3600)));
        UUID ticket = UUID.randomUUID();
        start(ticket);
        int audits = db.queryForObject("SELECT count(*) FROM audit_event", Integer.class);

        var active = repairs.receipt(room, ticket);
        assertEquals(ticket, active.ticketId());
        assertEquals(room, active.roomId());
        assertEquals(room, active.blockRoomId());
        assertTrue(active.exists());
        assertNotNull(active.blockedAt());
        assertNull(active.releasedAt());
        assertEquals(java.util.List.of(application), active.applicationIds());
        assertFalse(active.fencingActive());

        var wrongRoom = repairs.receipt(otherRoom, ticket);
        assertEquals(room, wrongRoom.blockRoomId());
        assertTrue(wrongRoom.exists());
        var missing = repairs.receipt(room, UUID.randomUUID());
        assertFalse(missing.exists());
        assertNull(missing.blockRoomId());
        assertEquals(audits, db.queryForObject("SELECT count(*) FROM audit_event", Integer.class));

        release(ticket);
        var released = repairs.receipt(room, ticket);
        assertTrue(released.exists());
        assertNotNull(released.releasedAt());
        assertTrue(released.fencingActive());
    }

    @Test
    void anOverlappingNewBookingCannotSurviveAConcurrentRoomClosure() throws Exception {
        UUID ticket = UUID.randomUUID();
        var ready = new CyclicBarrier(2);
        UUID booked;
        try (var pool = Executors.newFixedThreadPool(2)) {
            var create = pool.submit(() -> {
                ready.await(5, TimeUnit.SECONDS);
                try {
                    return seats.book(STUDENT, seat, DAY, 10, 12).id();
                } catch (ResponseStatusException e) {
                    assertEquals(HttpStatus.CONFLICT, e.getStatusCode());
                    assertTrue(e.getReason().contains("维修"));
                    return null;
                }
            });
            var closure = pool.submit(() -> {
                ready.await(5, TimeUnit.SECONDS);
                start(ticket);
                return true;
            });
            booked = create.get(10, TimeUnit.SECONDS);
            assertTrue(closure.get(10, TimeUnit.SECONDS));
        }
        assertTrue(seats.search(STUDENT, DAY, 10, 12, room, null).isEmpty());
        assertEquals(0, db.queryForObject("""
            SELECT count(*) FROM seat_reservation WHERE seat_id=? AND repair_ticket IS NULL
            """, Integer.class, seat));
        if (booked != null) {
            assertEquals("CANCELLED_REPAIR", history(booked).status());
            assertEquals(ticket, history(booked).repairTicket());
        }
    }

    private void start(UUID ticket) {
        tx.executeWithoutResult(t -> repairs.start(room, ticket, MANAGER));
    }

    private void release(UUID ticket) {
        tx.executeWithoutResult(t -> repairs.release(room, ticket, MANAGER));
    }

    private SeatService.Reservation history(UUID id) {
        return seats.history(STUDENT).stream().filter(r -> r.id().equals(id)).findFirst().orElseThrow();
    }

    private int notificationCount(UUID ticket) {
        return db.queryForObject("SELECT count(*) FROM notification_outbox WHERE business_key LIKE ?",
                Integer.class, "M3:" + ticket + ":seat:%");
    }

    private String mailSubject(UUID ticket, UUID booking) {
        return db.queryForObject("SELECT subject FROM notification_outbox WHERE business_key=? AND username=?",
                String.class, "M3:" + ticket + ":seat:" + booking, STUDENT);
    }

    private ResponseStatusException conflict(Runnable action) {
        var error = assertThrows(ResponseStatusException.class, action::run);
        assertEquals(HttpStatus.CONFLICT, error.getStatusCode());
        return error;
    }
}
