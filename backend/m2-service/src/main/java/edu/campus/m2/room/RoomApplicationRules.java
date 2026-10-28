package edu.campus.m2.room;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

@Component
public class RoomApplicationRules {
    public record Options(String timeZone, String intervalConvention, int timeStepMinutes, int minLeadMinutes,
                          int maxDurationMinutes, int maxAdvanceDays, boolean allowCrossDay,
                          String checkScope, boolean checksM2ReservationConflicts, boolean checksOtherModules) {}
    private final Options options;
    public RoomApplicationRules(@Value("${campus.m2.rooms.time-step-minutes:30}") int step,
                                @Value("${campus.m2.rooms.min-lead-minutes:60}") int lead,
                                @Value("${campus.m2.rooms.max-duration-minutes:480}") int duration,
                                @Value("${campus.m2.rooms.max-advance-days:30}") int advance) {
        if (step < 1 || step > 60 || 60 % step != 0 || lead < 0 || lead > 525600
                || duration < step || duration > 1440 || duration % step != 0 || advance < 1 || advance > 365) {
            throw new IllegalArgumentException("Invalid M2 room application rule configuration");
        }
        options = new Options("Asia/Shanghai", "[start,end)", step, lead, duration, advance, false,
                "LOCAL_ROOM_RULES_ONLY", false, false);
    }
    public Options options() { return options; }
}
