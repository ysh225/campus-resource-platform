package edu.campus.m2.application;

import edu.campus.m2.room.RoomCatalog;
import edu.campus.m2.room.RoomApplicationRules;
import java.time.Instant;
import java.util.List;

/** Immutable submission receipt, not a live application status projection. Times are UTC instants. */
public record ApplicationReceipt(String applicationId, String applicantId, String applicantName, String applicantDepartmentId,
        RoomCatalog.Room room, List<RoomCatalog.OpeningWindow> openingWindows, Instant startTime, Instant endTime, int attendeeCount, String purpose,
        ApprovalStateMachine.Status status, Integer currentStep, Instant createdAt, Instant approvalDeadline,
        long version, ApprovalPolicyService.Policy policy, RoomApplicationRules.Options rules, List<Stage> stages) {
    public ApplicationReceipt {
        openingWindows = openingWindows == null ? List.of() : List.copyOf(openingWindows);
        stages = List.copyOf(stages);
    }
    public record Stage(int stepNumber, String name, String approverId, String approverName, int timeoutMinutes,
                        ApprovalStateMachine.StageStatus status, Instant deadline) {}
}
