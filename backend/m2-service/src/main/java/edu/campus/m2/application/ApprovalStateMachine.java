package edu.campus.m2.application;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

/** Pure state model only; live authorization, transactions and persistence belong to future action services. */
public final class ApprovalStateMachine {
    public enum Status { PENDING_APPROVAL, APPROVED, REJECTED, CANCELLED, EXPIRED }
    public enum StageStatus { WAITING, PENDING, APPROVED, REJECTED, SKIPPED }
    public record State(Status status, Integer currentStep, List<StageStatus> stages) {
        public State { stages = List.copyOf(stages); }
    }

    public State start(int count) {
        if (count < 1 || count > 10) throw ApplicationProblem.invalid("审批环节数量必须在1～10之间");
        List<StageStatus> stages = new ArrayList<>();
        for (int i = 0; i < count; i++) stages.add(i == 0 ? StageStatus.PENDING : StageStatus.WAITING);
        return new State(Status.PENDING_APPROVAL, 1, stages);
    }

    public State approve(State state, int step, Instant now, Instant deadline) {
        actionable(state, step, now, deadline);
        List<StageStatus> stages = new ArrayList<>(state.stages());
        stages.set(step - 1, StageStatus.APPROVED);
        if (step == stages.size()) return new State(Status.APPROVED, null, stages);
        stages.set(step, StageStatus.PENDING);
        return new State(Status.PENDING_APPROVAL, step + 1, stages);
    }
    public State reject(State state, int step, Instant now, Instant deadline) {
        actionable(state, step, now, deadline);
        return finish(state, Status.REJECTED, StageStatus.REJECTED);
    }
    public State cancel(State state) {
        pending(state);
        return finish(state, Status.CANCELLED, StageStatus.SKIPPED);
    }
    public State expire(State state, Instant now, Instant deadline) {
        pending(state);
        if (now.isBefore(deadline)) throw conflict();
        return finish(state, Status.EXPIRED, StageStatus.SKIPPED);
    }
    private State finish(State state, Status target, StageStatus currentStatus) {
        List<StageStatus> stages = new ArrayList<>(state.stages());
        stages.set(state.currentStep() - 1, currentStatus);
        for (int i = state.currentStep(); i < stages.size(); i++) stages.set(i, StageStatus.SKIPPED);
        return new State(target, null, stages);
    }
    private void actionable(State state, int step, Instant now, Instant deadline) {
        pending(state);
        if (state.currentStep() != step || !now.isBefore(deadline)) throw conflict();
    }
    private void pending(State state) {
        if (state.status() != Status.PENDING_APPROVAL || state.currentStep() == null
                || state.currentStep() < 1 || state.currentStep() > state.stages().size()) throw conflict();
        for (int i = 0; i < state.stages().size(); i++) {
            StageStatus expected = i < state.currentStep() - 1 ? StageStatus.APPROVED
                    : i == state.currentStep() - 1 ? StageStatus.PENDING : StageStatus.WAITING;
            if (state.stages().get(i) != expected) throw conflict();
        }
    }
    private ApplicationProblem conflict() {
        return ApplicationProblem.conflict("INVALID_STATE_TRANSITION", "申请状态、审批环节或截止时间不允许此操作");
    }
}
