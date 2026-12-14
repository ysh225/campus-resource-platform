package edu.campus.transport;

import org.springframework.http.HttpStatusCode;
import org.springframework.web.server.ResponseStatusException;

/** A provider-side internal API rejection with a stable machine-readable code. */
public final class InternalApiFailure extends ResponseStatusException {
    private final String code;

    public InternalApiFailure(HttpStatusCode status, String code, String reason) {
        super(status, reason);
        this.code = code;
    }

    public String code() {
        return code;
    }
}
