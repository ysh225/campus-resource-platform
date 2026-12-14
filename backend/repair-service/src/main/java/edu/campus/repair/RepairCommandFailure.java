package edu.campus.repair;

import org.springframework.http.HttpStatus;
import org.springframework.web.server.ResponseStatusException;

/** A safe public response for a command whose cross-service outcome is not complete. */
final class RepairCommandFailure extends ResponseStatusException {
    private final RepairCommands.CommandView command;

    RepairCommandFailure(RepairCommands.CommandView command) {
        super(status(command), message(command));
        this.command = command;
    }

    RepairCommands.CommandView command() {
        return command;
    }

    private static HttpStatus status(RepairCommands.CommandView command) {
        return command.needsReview() || command.status() == RepairCommandStatus.REJECTED
                ? HttpStatus.CONFLICT
                : HttpStatus.SERVICE_UNAVAILABLE;
    }

    private static String message(RepairCommands.CommandView command) {
        if (command.needsReview()) {
            return "操作结果需要重新核验，系统已暂停自动重试，相关业务仍保持限制。";
        }
        if (command.status() == RepairCommandStatus.REJECTED) {
            return "关联服务明确拒绝了本次操作。";
        }
        return "操作正在安全同步，结果尚未确认，请稍后刷新工单。";
    }
}
