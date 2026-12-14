package edu.campus.transport;

import java.time.Duration;
import org.springframework.http.HttpStatusCode;
import org.springframework.web.server.ResponseStatusException;

/** A dependency failure with a stable code and whether an external effect is possible. */
public final class InternalServiceFailure extends ResponseStatusException {
    public enum Stage { RESPONSE, TRANSPORT }

    private final String code;
    private final boolean outcomeUnknown;
    private final Duration retryAfter;
    private final Stage stage;

    public InternalServiceFailure(
            HttpStatusCode status,
            String code,
            String reason,
            boolean outcomeUnknown,
            Duration retryAfter) {
        this(status, code, reason, outcomeUnknown, retryAfter, Stage.RESPONSE, null);
    }

    public InternalServiceFailure(
            HttpStatusCode status,
            String code,
            String reason,
            boolean outcomeUnknown,
            Duration retryAfter,
            Throwable cause) {
        this(status, code, reason, outcomeUnknown, retryAfter, Stage.RESPONSE, cause);
    }

    public InternalServiceFailure(
            HttpStatusCode status,
            String code,
            String reason,
            boolean outcomeUnknown,
            Duration retryAfter,
            Stage stage,
            Throwable cause) {
        super(status, reason, cause);
        this.code = code;
        this.outcomeUnknown = outcomeUnknown;
        this.retryAfter = retryAfter;
        this.stage = stage;
    }

    public String code() {
        return code;
    }

    public boolean outcomeUnknown() {
        return outcomeUnknown;
    }

    public Duration retryAfter() {
        return retryAfter;
    }

    public Stage stage() {
        return stage;
    }
}
