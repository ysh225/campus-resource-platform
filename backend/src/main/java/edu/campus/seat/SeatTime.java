package edu.campus.seat;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.Environment;
import org.springframework.core.env.Profiles;

@Configuration
class SeatTime {
    static final Duration CHECK_IN_WINDOW = Duration.ofMinutes(15);
    static final ZoneId CAMPUS_ZONE = ZoneId.of("Asia/Shanghai");

    @Bean
    Clock campusClock(Environment environment) {
        String instant = environment.getProperty("CAMPUS_DEMO_INSTANT", "");
        if (environment.acceptsProfiles(Profiles.of("local")) && !instant.isBlank()) {
            return Clock.fixed(Instant.parse(instant), CAMPUS_ZONE);
        }
        return Clock.system(CAMPUS_ZONE);
    }
}
