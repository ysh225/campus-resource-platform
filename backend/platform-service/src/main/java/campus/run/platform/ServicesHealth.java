package campus.run.platform;

import java.net.http.HttpClient;
import java.time.Duration;
import java.util.List;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.actuate.health.Health;
import org.springframework.boot.actuate.health.HealthIndicator;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClient;
import org.springframework.web.client.RestClientException;

@Component("services")
class ServicesHealth implements HealthIndicator {
    private final List<String> urls;
    private final RestClient http;

    ServicesHealth(@Value("${campus.seat.url}") String seat, @Value("${campus.approval.url}") String approval,
                   @Value("${campus.repair.url}") String repair) {
        urls = List.of(seat, approval, repair);
        var factory = new JdkClientHttpRequestFactory(HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(1)).build());
        factory.setReadTimeout(Duration.ofSeconds(2));
        http = RestClient.builder().requestFactory(factory).build();
    }

    public Health health() {
        for (var url : urls) {
            try {
                http.get().uri(url + "/actuator/health/readiness").retrieve().toBodilessEntity();
            } catch (RestClientException failure) {
                return Health.down().build();
            }
        }
        return Health.up().build();
    }
}
