package edu.campus.m2;
import edu.campus.common.ApiResponse;
import java.time.Duration;
import java.net.http.HttpClient;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.client.RestClient;
@RestController
public class IntegrationController {
 private final RestClient client;
 public IntegrationController(@Value("${campus.m1-url}") String url) {
  var http=HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build();
  var factory=new JdkClientHttpRequestFactory(http);
  factory.setReadTimeout(Duration.ofSeconds(5));
  client=RestClient.builder().baseUrl(url).requestFactory(factory).build();
 }
 @GetMapping("/api/m2/integration-check")
 public ApiResponse<Object> check() {
  return ApiResponse.ok(client.get().uri("/api/m1/ping").retrieve().body(Object.class));
 }
}
