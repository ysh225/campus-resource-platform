package edu.campus.m2.application;

import edu.campus.m2.room.RoomApplicationRules;
import edu.campus.m2.room.RoomService;
import edu.campus.m2.security.CurrentUser;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.UUID;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class ApplicationWriter {
    private final RoomService rooms;
    private final RoomApplicationRules rules;
    private final ApprovalPolicyService policies;
    private final ApplicationStore store;
    private final Clock clock;
    public ApplicationWriter(RoomService rooms, RoomApplicationRules rules, ApprovalPolicyService policies, ApplicationStore store, Clock clock) {
        this.rooms = rooms; this.rules = rules; this.policies = policies; this.store = store; this.clock = clock;
    }
    @Transactional
    public ApplicationReceipt create(CurrentUser user, String key, String hash, ApplicationSubmissionService.Canonical request) {
        rooms.requireEligible(request.roomId(), request.checkRequest());
        var room = rooms.requireApplicationRoom(request.roomId());
        var openingWindows = rooms.detail(room.id()).openingWindows();
        var policy = policies.resolve(room.departmentId(), user);
        Instant now = clock.instant().truncatedTo(ChronoUnit.MICROS);
        Instant cutoff = request.startTime().minus(Duration.ofMinutes(policy.approvalCutoffMinutes()));
        Instant deadline = earlier(now.plus(Duration.ofMinutes(policy.totalTimeoutMinutes())), cutoff);
        if (!deadline.isAfter(now)) throw ApplicationProblem.conflict("NO_APPROVAL_WINDOW", "开始时间前没有足够的审批窗口");
        var state = new ApprovalStateMachine().start(policy.steps().size());
        var stages = new ArrayList<ApplicationReceipt.Stage>();
        for (var step : policy.steps()) {
            Instant stageDeadline = step.stepNumber() == 1 ? earlier(now.plus(Duration.ofMinutes(step.timeoutMinutes())), deadline) : null;
            stages.add(new ApplicationReceipt.Stage(step.stepNumber(), step.name(), step.approverId(), step.approverName(),
                    step.timeoutMinutes(), state.stages().get(step.stepNumber() - 1), stageDeadline));
        }
        var receipt = new ApplicationReceipt("m2-app-" + UUID.randomUUID(), user.userId(), user.displayName(), user.departmentId(),
                room, openingWindows, request.startTime(), request.endTime(), request.attendeeCount(), request.purpose(), state.status(), state.currentStep(),
                now, deadline, 0, policy, rules.options(), java.util.List.copyOf(stages));
        store.insert(receipt, key, hash);
        return receipt;
    }
    private Instant earlier(Instant a, Instant b) { return a.isBefore(b) ? a : b; }
}
