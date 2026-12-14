package edu.campus.repair;

import java.util.Set;

enum RepairCommandStatus {
    PENDING,
    RETRYABLE,
    UNCERTAIN,
    SUCCEEDED,
    REJECTED,
    NEEDS_REVIEW;

    static final Set<RepairCommandStatus> RETRY_STATES =
            Set.of(PENDING, RETRYABLE, UNCERTAIN);
    static final Set<RepairCommandStatus> BLOCKING_STATES =
            Set.of(PENDING, RETRYABLE, UNCERTAIN, NEEDS_REVIEW);

    static RepairCommandStatus parse(String value) {
        return value == null ? PENDING : valueOf(value);
    }
}
