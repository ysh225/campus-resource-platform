package edu.campus.seat;

import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;

final class SeatTime {
    static final Duration CHECK_IN_WINDOW = Duration.ofMinutes(15);
    static final ZoneId CAMPUS_ZONE = ZoneId.of("Asia/Shanghai");

    record CheckInWindow(Instant opens, Instant deadline) {}

    static CheckInWindow checkInWindow(Instant start, Instant created, Instant end) {
        Instant opens = created.isAfter(start) ? created : start;
        Instant deadline = opens.plus(CHECK_IN_WINDOW);
        return new CheckInWindow(opens, deadline.isBefore(end) ? deadline : end);
    }

    private SeatTime() {}
}
