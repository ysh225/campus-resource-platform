package edu.campus.transport;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.http.HttpClient;
import java.time.Duration;
import java.time.Instant;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import org.springframework.http.HttpStatusCode;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.web.client.RestClient;

/** Transport for authenticated, bounded calls on the private service network. */
public final class InternalHttp {
    static final String TOKEN_HEADER = "X-Campus-Service-Token";
    private static final long MAX_RETRY_AFTER_SECONDS = 365L * 86400L;
    private static final Duration MAX_RETRY_AFTER = Duration.ofSeconds(MAX_RETRY_AFTER_SECONDS);
    private static final ObjectMapper JSON = new ObjectMapper();

    private InternalHttp() {}

    public static RestClient client(String baseUrl, String token) {
        if (token == null || token.isBlank()) throw new IllegalArgumentException("Missing internal service token");
        var http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(2)).build();
        var requests = new JdkClientHttpRequestFactory(http);
        requests.setReadTimeout(Duration.ofSeconds(6));
        return RestClient.builder().baseUrl(baseUrl).requestFactory(requests)
                .defaultHeader(TOKEN_HEADER, token)
                .requestInterceptor((request, body, execution) -> {
                    try {
                        return execution.execute(request, body);
                    } catch (java.io.IOException error) {
                        throw new InternalServiceFailure(
                                HttpStatusCode.valueOf(503),
                                "DEPENDENCY_TRANSPORT_UNKNOWN",
                                "关联服务暂时不可用，请稍后重试",
                                true,
                                null,
                                InternalServiceFailure.Stage.TRANSPORT,
                                error);
                    }
                })
                .defaultStatusHandler(HttpStatusCode::isError, (request, response) -> {
                    var status = response.getStatusCode();
                    String code = "DEPENDENCY_HTTP_" + status.value();
                    String message = "关联服务拒绝了该操作";
                    try {
                        JsonNode json = JSON.readTree(response.getBody().readNBytes(8192));
                        if (json != null && json.path("code").isTextual() && !json.get("code").asText().isBlank()) {
                            code = stableCode(json.get("code").asText());
                        }
                        if (json != null && json.path("message").isTextual()) {
                            message = json.get("message").asText();
                        }
                    } catch (java.io.IOException ignored) { /* A non-JSON error still has an HTTP status. */ }
                    Duration retryAfter = parseRetryAfter(
                            response.getHeaders().getFirst("Retry-After"), Instant.now());
                    throw new InternalServiceFailure(
                            status,
                            code,
                            message,
                            status.is5xxServerError(),
                            retryAfter);
                }).build();
    }

    public static Duration parseRetryAfter(String headerValue, Instant now) {
        if (headerValue == null) return null;
        String trimmed = headerValue.trim();
        if (trimmed.isEmpty()) return null;
        if (trimmed.chars().allMatch(c -> c >= '0' && c <= '9')) {
            try {
                long seconds = Long.parseLong(trimmed);
                return Duration.ofSeconds(Math.min(seconds, MAX_RETRY_AFTER_SECONDS));
            } catch (NumberFormatException overflow) {
                return MAX_RETRY_AFTER;
            }
        }
        try {
            Instant target = ZonedDateTime.parse(trimmed, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant();
            Duration delta = Duration.between(now, target);
            if (delta.isNegative()) return Duration.ZERO;
            return delta.compareTo(MAX_RETRY_AFTER) > 0 ? MAX_RETRY_AFTER : delta;
        } catch (DateTimeParseException ignored) {
            return null;
        }
    }

    private static String stableCode(String value) {
        String normalized = value.toUpperCase(java.util.Locale.ROOT)
                .replaceAll("[^A-Z0-9_.:-]", "_");
        return normalized.substring(0, Math.min(80, normalized.length()));
    }
}
