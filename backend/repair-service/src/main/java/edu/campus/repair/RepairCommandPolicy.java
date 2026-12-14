package edu.campus.repair;

import edu.campus.transport.InternalApiFailure;
import edu.campus.transport.InternalServiceFailure;
import java.time.Duration;
import java.time.Instant;
import org.springframework.web.client.RestClientException;

final class RepairCommandPolicy {
    private static final int[] BACKOFF_SECONDS = {2, 5, 10, 20, 30, 60};

    record FailureDecision(RepairCommandStatus status, String code, Duration retryDelay) {}

    private RepairCommandPolicy() {}

    static FailureDecision classify(
            Throwable failure,
            int attemptCount,
            Instant firstAttemptAt,
            Instant now,
            int maxAttempts,
            Duration maxWindow,
            Duration defaultDelay) {
        if (attemptCount >= maxAttempts ||
                (firstAttemptAt != null && !now.isBefore(firstAttemptAt.plus(maxWindow)))) {
            return new FailureDecision(
                    RepairCommandStatus.NEEDS_REVIEW, "RETRY_EXHAUSTED", Duration.ZERO);
        }
        Instant budgetDeadline = firstAttemptAt == null ? null : firstAttemptAt.plus(maxWindow);
        if (failure instanceof InternalServiceFailure remote) {
            int status = remote.getStatusCode().value();
            if (status == 429) {
                Duration delay = remote.retryAfter();
                return retryOrExhaust(
                        RepairCommandStatus.RETRYABLE,
                        remote.code(),
                        delay == null ? defaultDelay : delay,
                        now,
                        budgetDeadline);
            }
            if (status >= 400 && status < 500) {
                return new FailureDecision(
                        RepairCommandStatus.NEEDS_REVIEW, remote.code(), Duration.ZERO);
            }
            if (remote.outcomeUnknown() || status >= 500) {
                return retryOrExhaust(
                        RepairCommandStatus.UNCERTAIN, remote.code(), defaultDelay, now, budgetDeadline);
            }
        }
        if (failure instanceof InternalApiFailure internal) {
            return internal.getStatusCode().is4xxClientError()
                    ? new FailureDecision(RepairCommandStatus.NEEDS_REVIEW, internal.code(), Duration.ZERO)
                    : retryOrExhaust(
                            RepairCommandStatus.UNCERTAIN, internal.code(), defaultDelay, now, budgetDeadline);
        }
        if (failure instanceof RestClientException) {
            return retryOrExhaust(
                    RepairCommandStatus.UNCERTAIN,
                    "INVALID_DEPENDENCY_RESPONSE",
                    defaultDelay,
                    now,
                    budgetDeadline);
        }
        return retryOrExhaust(
                RepairCommandStatus.UNCERTAIN,
                "COMMAND_DELIVERY_FAILED",
                defaultDelay,
                now,
                budgetDeadline);
    }

    private static FailureDecision retryOrExhaust(
            RepairCommandStatus status,
            String code,
            Duration delay,
            Instant now,
            Instant budgetDeadline) {
        if (budgetDeadline != null && !now.plus(delay).isBefore(budgetDeadline)) {
            return new FailureDecision(
                    RepairCommandStatus.NEEDS_REVIEW, "RETRY_EXHAUSTED", Duration.ZERO);
        }
        return new FailureDecision(status, code, delay);
    }

    static Duration backoff(int attemptCount) {
        int index = Math.max(0, Math.min(BACKOFF_SECONDS.length - 1, attemptCount - 1));
        return Duration.ofSeconds(BACKOFF_SECONDS[index]);
    }
}
