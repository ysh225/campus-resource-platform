package edu.campus.approval;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.time.Clock;

@Component
@ConditionalOnProperty(name = "campus.jobs.enabled", havingValue = "true", matchIfMissing = true)
class ApprovalExpiry {
    private final ApplicationWorkflow workflow;
    private final Clock clock;

    ApprovalExpiry(ApplicationWorkflow workflow, Clock clock) {
        this.workflow = workflow;
        this.clock = clock;
    }

    @Scheduled(fixedDelayString = "${CAMPUS_APPROVAL_POLL_MS:15000}")
    public void run() {
        for (var id : workflow.overdue(clock.instant())) workflow.expire(id);
    }
}
