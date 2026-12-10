package edu.campus.transport;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.http.HttpClient;
import java.time.Duration;
import org.springframework.http.HttpStatus;
import org.springframework.http.HttpStatusCode;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.web.client.RestClient;
import org.springframework.web.server.ResponseStatusException;

/** Transport for authenticated, bounded calls on the private service network. */
public final class InternalHttp {
    static final String TOKEN_HEADER = "X-Campus-Service-Token";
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
                        throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "关联服务暂时不可用，请稍后重试", error);
                    }
                })
                .defaultStatusHandler(HttpStatusCode::isError, (request, response) -> {
                    var status = response.getStatusCode();
                    if (status.is5xxServerError()) throw new ResponseStatusException(
                            HttpStatus.SERVICE_UNAVAILABLE, "关联服务暂时不可用，请稍后重试");
                    String message = "关联服务拒绝了该操作";
                    try {
                        JsonNode json = JSON.readTree(response.getBody().readNBytes(8192));
                        if (json != null && json.path("message").isTextual()) message = json.get("message").asText();
                    } catch (java.io.IOException ignored) { /* A non-JSON error still has an HTTP status. */ }
                    throw new ResponseStatusException(status, message);
                }).build();
    }
}
