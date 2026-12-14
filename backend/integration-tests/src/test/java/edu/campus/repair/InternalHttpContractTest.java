package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.sun.net.httpserver.HttpServer;
import edu.campus.transport.InternalHttp;
import edu.campus.transport.InternalServiceFailure;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.web.client.RestClientException;

class InternalHttpContractTest {
    private HttpServer server;
    private String baseUrl;

    @BeforeEach
    void start() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/forbidden", exchange -> respond(exchange, 403,
                "{\"code\":\"M1_FORBIDDEN\",\"message\":\"denied\"}", null));
        server.createContext("/busy", exchange -> respond(exchange, 429,
                "{\"code\":\"M1_BUSY\"}", "7"));
        server.createContext("/busy-long", exchange -> respond(exchange, 429,
                "{\"code\":\"M1_BUSY\"}", "86401"));
        server.createContext("/busy-date", exchange -> respond(exchange, 429,
                "{\"code\":\"M1_BUSY\"}", "Mon, 21 Oct 2030 07:28:00 GMT"));
        server.createContext("/busy-invalid", exchange -> respond(exchange, 429,
                "{\"code\":\"M1_BUSY\"}", "not-a-valid-header"));
        server.createContext("/unavailable", exchange -> respond(exchange, 503,
                "{\"code\":\"M1_UNAVAILABLE\"}", null));
        server.createContext("/disconnect", exchange -> exchange.close());
        server.createContext("/malformed", exchange -> respond(exchange, 200, "{}", null));
        server.start();
        baseUrl = "http://127.0.0.1:" + server.getAddress().getPort();
    }

    @AfterEach
    void stop() {
        server.stop(0);
    }

    @Test
    void exposesStableCodesOriginalStatusesAndRetryAfter() {
        var http = InternalHttp.client(baseUrl, "internal-token");

        assertThatThrownBy(() -> http.get().uri("/forbidden").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class, failure -> {
                    assertThat(failure.getStatusCode().value()).isEqualTo(403);
                    assertThat(failure.code()).isEqualTo("M1_FORBIDDEN");
                    assertThat(failure.outcomeUnknown()).isFalse();
                    assertThat(failure.stage()).isEqualTo(InternalServiceFailure.Stage.RESPONSE);
                });
        assertThatThrownBy(() -> http.get().uri("/busy").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class,
                        failure -> assertThat(failure.retryAfter()).isEqualTo(Duration.ofSeconds(7)));
        assertThatThrownBy(() -> http.get().uri("/busy-long").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class,
                        failure -> assertThat(failure.retryAfter()).isEqualTo(Duration.ofSeconds(86401)));
        assertThatThrownBy(() -> http.get().uri("/busy-date").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class,
                        failure -> assertThat(failure.retryAfter()).isNotNull().isGreaterThan(Duration.ofMinutes(15)));
        assertThatThrownBy(() -> http.get().uri("/busy-invalid").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class,
                        failure -> assertThat(failure.retryAfter()).isNull());
        assertThatThrownBy(() -> http.get().uri("/unavailable").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class,
                        failure -> assertThat(failure.outcomeUnknown()).isTrue());
        assertThatThrownBy(() -> http.get().uri("/disconnect").retrieve().body(String.class))
                .isInstanceOfSatisfying(InternalServiceFailure.class, failure -> {
                    assertThat(failure.stage()).isEqualTo(InternalServiceFailure.Stage.TRANSPORT);
                    assertThat(failure.outcomeUnknown()).isTrue();
                });
    }

    @Test
    void rejectsMissingInternalTokenBeforeSendingARequest() {
        assertThatThrownBy(() -> InternalHttp.client(baseUrl, " "))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void malformedSuccessfulBodyIsAProtocolFailure() {
        var http = InternalHttp.client(baseUrl, "internal-token");
        assertThatThrownBy(() -> http.get().uri("/malformed").retrieve()
                .body(new ParameterizedTypeReference<List<UUID>>() {}))
                .isInstanceOf(RestClientException.class);
    }

    private static void respond(
            com.sun.net.httpserver.HttpExchange exchange, int status, String body, String retryAfter)
            throws IOException {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        if (retryAfter != null) exchange.getResponseHeaders().set("Retry-After", retryAfter);
        exchange.sendResponseHeaders(status, bytes.length);
        exchange.getResponseBody().write(bytes);
        exchange.close();
    }
}
