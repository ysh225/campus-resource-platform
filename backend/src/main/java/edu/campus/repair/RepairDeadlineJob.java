package edu.campus.repair;

import java.time.Clock;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name="campus.jobs.enabled", havingValue="true", matchIfMissing=true)
class RepairDeadlineJob {
    private final RepairOrders orders;
    private final Clock clock;

    RepairDeadlineJob(RepairOrders orders, Clock clock) {
        this.orders = orders;
        this.clock = clock;
    }

    @Scheduled(fixedDelayString="${CAMPUS_REPAIR_POLL_MS:15000}")
    void scan() {
        for (var id : orders.unrouted()) orders.retryAlerts(id);
        for (var id : orders.due(clock.instant())) orders.escalate(id);
    }
}
