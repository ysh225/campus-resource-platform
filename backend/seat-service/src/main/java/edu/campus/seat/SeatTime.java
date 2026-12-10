package edu.campus.seat;

import java.time.Duration;
import java.time.ZoneId;

final class SeatTime {
    static final Duration CHECK_IN_WINDOW = Duration.ofMinutes(15);
    static final ZoneId CAMPUS_ZONE = ZoneId.of("Asia/Shanghai");

    private SeatTime() {}
}
