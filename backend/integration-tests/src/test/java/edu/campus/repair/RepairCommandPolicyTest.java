package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;

import edu.campus.transport.InternalHttp;
import edu.campus.transport.InternalServiceFailure;
import java.time.Duration;
import java.time.Instant;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpStatusCode;
import org.springframework.web.client.RestClientException;

class RepairCommandPolicyTest {
    private static final Instant NOW = Instant.parse("2030-01-01T00:00:00Z");
    private static final Duration LOCAL_BACKOFF = Duration.ofSeconds(5);

    @Test
    void preservesRetryAfterForRateLimitsAndTreatsUnknownFourHundredsAsReview() {
        var rateLimited = new InternalServiceFailure(
                HttpStatusCode.valueOf(429), "M1_BUSY", "busy", false, Duration.ofSeconds(7));
        var retry = classify(rateLimited, 1, NOW, 20);
        assertThat(retry.status()).isEqualTo(RepairCommandStatus.RETRYABLE);
        assertThat(retry.code()).isEqualTo("M1_BUSY");
        assertThat(retry.retryDelay()).isEqualTo(Duration.ofSeconds(7));

        var forbidden = new InternalServiceFailure(
                HttpStatusCode.valueOf(403), "M1_FORBIDDEN", "configuration", false, null);
        var review = classify(forbidden, 1, NOW, 20);
        assertThat(review.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(review.code()).isEqualTo("M1_FORBIDDEN");
    }

    @Test
    void distinguishesTemporaryServerFailureFromMalformedSuccess() {
        var unavailable = new InternalServiceFailure(
                HttpStatusCode.valueOf(503), "DEPENDENCY_TRANSPORT_UNKNOWN", "offline", true, null);
        assertThat(classify(unavailable, 1, NOW, 20).status())
                .isEqualTo(RepairCommandStatus.UNCERTAIN);

        var malformed = new RestClientException("invalid response");
        var decision = classify(malformed, 1, NOW, 20);
        assertThat(decision.status()).isEqualTo(RepairCommandStatus.UNCERTAIN);
        assertThat(decision.code()).isEqualTo("INVALID_DEPENDENCY_RESPONSE");
    }

    @Test
    void retryBudgetSurvivesAsPersistedTimeAndStopsAtEitherBound() {
        var byCount = classify(new RestClientException("lost"), 20, NOW, 20);
        assertThat(byCount.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(byCount.code()).isEqualTo("RETRY_EXHAUSTED");

        var byTime = classify(new RestClientException("lost"), 2,
                NOW.minus(Duration.ofMinutes(15)), 20);
        assertThat(byTime.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(byTime.code()).isEqualTo("RETRY_EXHAUSTED");
    }

    @Test
    void retryAfterCannotEscapeTheRemainingRecoveryBudget() {
        var remote = new InternalServiceFailure(
                HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, Duration.ofSeconds(86400));
        var decision = RepairCommandPolicy.classify(
                remote, 1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2));
        assertThat(decision.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(decision.code()).isEqualTo("RETRY_EXHAUSTED");

        var exactBoundary = new InternalServiceFailure(
                HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, Duration.ofSeconds(900));
        assertThat(RepairCommandPolicy.classify(
                exactBoundary, 1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2)).status())
                .isEqualTo(RepairCommandStatus.NEEDS_REVIEW);

        var justInside = new InternalServiceFailure(
                HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, Duration.ofSeconds(899));
        var allowed = RepairCommandPolicy.classify(
                justInside, 1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2));
        assertThat(allowed.status()).isEqualTo(RepairCommandStatus.RETRYABLE);
        assertThat(allowed.retryDelay()).isEqualTo(Duration.ofSeconds(899));

        // Valid long Retry-After > 86400s and valid HTTP-date values must never fall back to short local backoff.
        Duration overDay = InternalHttp.parseRetryAfter("86401", NOW);
        assertThat(overDay).isEqualTo(Duration.ofSeconds(86401));
        assertThat(RepairCommandPolicy.classify(
                new InternalServiceFailure(HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, overDay),
                1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2)).status())
                .isEqualTo(RepairCommandStatus.NEEDS_REVIEW);

        Duration overflowDigits = InternalHttp.parseRetryAfter("99999999999999999999", NOW);
        assertThat(overflowDigits).isNotNull().isGreaterThan(Duration.ofMinutes(15));

        Duration futureDateLong = InternalHttp.parseRetryAfter("Wed, 02 Jan 2030 00:00:00 GMT", NOW);
        assertThat(futureDateLong).isEqualTo(Duration.ofDays(1));
        assertThat(RepairCommandPolicy.classify(
                new InternalServiceFailure(HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, futureDateLong),
                1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2)).status())
                .isEqualTo(RepairCommandStatus.NEEDS_REVIEW);

        Duration futureDateShort = InternalHttp.parseRetryAfter("Tue, 01 Jan 2030 00:00:45 GMT", NOW);
        assertThat(futureDateShort).isEqualTo(Duration.ofSeconds(45));
        var shortDateDecision = RepairCommandPolicy.classify(
                new InternalServiceFailure(HttpStatusCode.valueOf(429), "M1_RATE_LIMIT", "busy", false, futureDateShort),
                1, NOW, NOW, 20, Duration.ofMinutes(15), Duration.ofSeconds(2));
        assertThat(shortDateDecision.status()).isEqualTo(RepairCommandStatus.RETRYABLE);
        assertThat(shortDateDecision.retryDelay()).isEqualTo(Duration.ofSeconds(45));

        assertThat(InternalHttp.parseRetryAfter("-5", NOW)).isNull();
        assertThat(InternalHttp.parseRetryAfter("garbage", NOW)).isNull();
    }

    @Test
    void ordinaryBackoffAlsoStopsWhenItReachesTheRemainingBudget() {
        Instant almostExhausted = NOW.plus(Duration.ofMinutes(15)).minusSeconds(2);
        var remote = new InternalServiceFailure(
                HttpStatusCode.valueOf(503), "M1_UNAVAILABLE", "offline", true, null);
        var decision = RepairCommandPolicy.classify(
                remote, 2, NOW, almostExhausted, 20, Duration.ofMinutes(15), Duration.ofSeconds(5));
        assertThat(decision.status()).isEqualTo(RepairCommandStatus.NEEDS_REVIEW);
        assertThat(decision.code()).isEqualTo("RETRY_EXHAUSTED");
    }

    @Test
    void backoffIsBoundedAndDeterministic() {
        assertThat(RepairCommandPolicy.backoff(1)).isEqualTo(Duration.ofSeconds(2));
        assertThat(RepairCommandPolicy.backoff(2)).isEqualTo(Duration.ofSeconds(5));
        assertThat(RepairCommandPolicy.backoff(3)).isEqualTo(Duration.ofSeconds(10));
        assertThat(RepairCommandPolicy.backoff(4)).isEqualTo(Duration.ofSeconds(20));
        assertThat(RepairCommandPolicy.backoff(5)).isEqualTo(Duration.ofSeconds(30));
        assertThat(RepairCommandPolicy.backoff(6)).isEqualTo(Duration.ofSeconds(60));
        assertThat(RepairCommandPolicy.backoff(99)).isEqualTo(Duration.ofSeconds(60));
    }

    private static RepairCommandPolicy.FailureDecision classify(
            Throwable failure, int attempts, Instant firstAttempt, int maxAttempts) {
        return RepairCommandPolicy.classify(
                failure,
                attempts,
                firstAttempt,
                NOW,
                maxAttempts,
                Duration.ofMinutes(15),
                LOCAL_BACKOFF);
    }
}
