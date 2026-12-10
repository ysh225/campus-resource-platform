package edu.campus.time;

import java.time.Clock;
import java.time.Instant;
import java.time.ZoneId;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.Environment;
import org.springframework.core.env.Profiles;

@Configuration
public class CampusClock {
    static final ZoneId CAMPUS_ZONE = ZoneId.of("Asia/Shanghai");

    @Bean
    Clock businessClock(Environment environment) {
        String instant = environment.getProperty("CAMPUS_DEMO_INSTANT", "");
        if (environment.acceptsProfiles(Profiles.of("local")) && !instant.isBlank()) {
            return Clock.fixed(Instant.parse(instant), CAMPUS_ZONE);
        }
        return Clock.system(CAMPUS_ZONE);
    }
}
