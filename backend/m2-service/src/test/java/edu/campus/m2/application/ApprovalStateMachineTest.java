package edu.campus.m2.application;

import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;
import static edu.campus.m2.application.ApprovalStateMachine.Status.PENDING_APPROVAL;
import static edu.campus.m2.application.ApprovalStateMachine.Status.CANCELLED;
import static edu.campus.m2.application.ApprovalStateMachine.Status.EXPIRED;
import static edu.campus.m2.application.ApprovalStateMachine.StageStatus.*;

class ApprovalStateMachineTest {
    private final ApprovalStateMachine model = new ApprovalStateMachine();
    private final Instant now = Instant.parse("2026-11-01T00:00:00Z");
    private final Instant deadline = now.plusSeconds(60);
    @Test void startsWithOnlyTheFirstStagePending() {
        var state = model.start(3);
        assertEquals(PENDING_APPROVAL, state.status());
        assertEquals(1, state.currentStep());
        assertEquals(List.of(PENDING, WAITING, WAITING), state.stages());
    }
    @Test void allStagesMustApproveInOrder() {
        var first = model.approve(model.start(2), 1, now, deadline);
        assertEquals(PENDING_APPROVAL, first.status());
        assertEquals(2, first.currentStep());
        assertEquals(List.of(APPROVED, PENDING), first.stages());
        var complete = model.approve(first, 2, now, deadline);
        assertEquals(ApprovalStateMachine.Status.APPROVED, complete.status());
        assertNull(complete.currentStep());
        assertEquals(List.of(APPROVED, APPROVED), complete.stages());
    }
    @Test void rejectionEndsTheFlowAndSkipsRemainingStages() {
        var rejected = model.reject(model.start(3), 1, now, deadline);
        assertEquals(ApprovalStateMachine.Status.REJECTED, rejected.status());
        assertEquals(List.of(REJECTED, SKIPPED, SKIPPED), rejected.stages());
        assertNull(rejected.currentStep());
    }
    @Test void skippingOrRepeatingTheCurrentStageIsRejected() {
        var start = model.start(2);
        assertThrows(ApplicationProblem.class, () -> model.approve(start, 2, now, deadline));
        var second = model.approve(start, 1, now, deadline);
        assertThrows(ApplicationProblem.class, () -> model.approve(second, 1, now, deadline));
    }
    @Test void deadlineIsExclusiveEvenWhenScannerHasNotRun() {
        assertThrows(ApplicationProblem.class, () -> model.approve(model.start(2), 1, deadline, deadline));
        assertThrows(ApplicationProblem.class, () -> model.reject(model.start(2), 1, deadline, deadline));
        assertEquals(EXPIRED, model.expire(model.start(2), deadline, deadline).status());
        assertThrows(ApplicationProblem.class, () -> model.expire(model.start(2), now, deadline));
    }
    @Test void cancellationPreservesEarlierApprovalsAndStopsRemainingStages() {
        var second = model.approve(model.start(3), 1, now, deadline);
        var cancelled = model.cancel(second);
        assertEquals(CANCELLED, cancelled.status());
        assertEquals(List.of(APPROVED, SKIPPED, SKIPPED), cancelled.stages());
        assertThrows(ApplicationProblem.class, () -> model.approve(cancelled, 2, now, deadline));
    }
    @Test void terminalStatesCannotBeAdvanced() {
        var complete = model.approve(model.start(1), 1, now, deadline);
        assertThrows(ApplicationProblem.class, () -> model.approve(complete, 1, now, deadline));
        assertThrows(ApplicationProblem.class, () -> model.cancel(complete));
        assertThrows(ApplicationProblem.class, () -> model.expire(complete, deadline, deadline));
    }
    @Test void rejectsInvalidCountsAndMalformedPendingState() {
        assertThrows(ApplicationProblem.class, () -> model.start(0));
        assertThrows(ApplicationProblem.class, () -> model.start(11));
        var malformed = new ApprovalStateMachine.State(PENDING_APPROVAL, 1, List.of(PENDING, PENDING));
        assertThrows(ApplicationProblem.class, () -> model.approve(malformed, 1, now, deadline));
    }
}
