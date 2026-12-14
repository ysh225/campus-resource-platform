package edu.campus.repair;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name="campus.jobs.enabled", havingValue="true", matchIfMissing=true)
class RepairDeliveryJob {
    private final RepairCommands commands;

    RepairDeliveryJob(RepairCommands commands) {
        this.commands = commands;
    }

    @Scheduled(fixedDelayString="${campus.repair.delivery-poll-ms:2000}")
    void recover() {
        for (var key : commands.due()) {
            try {
                if (key.operation() == RepairCommands.Operation.NOTIFY) commands.deliverNotice(key);
                else commands.deliverSeat(key);
            } catch (RuntimeException failure) {
                commands.recordFailure(failure);
            }
        }
    }
}
