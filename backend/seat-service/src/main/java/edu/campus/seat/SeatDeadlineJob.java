package edu.campus.seat;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name = "campus.jobs.enabled", havingValue = "true", matchIfMissing = true)
class SeatDeadlineJob {
    private final SeatDeadlines deadlines;

    SeatDeadlineJob(SeatDeadlines deadlines) {
        this.deadlines = deadlines;
    }

    @Scheduled(fixedDelayString = "${campus.seat.scan-ms:15000}")
    void scan() {
        deadlines.processDue();
    }
}
