package edu.campus.platform;
import edu.campus.common.ApiResponse;
import java.util.Map;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.*;
@RestController
@RequestMapping("/api/platform")
public class SystemController {
 private final String version;
 public SystemController(@Value("${campus.version}") String version) { this.version=version; }
 @GetMapping("/ping")
 public ApiResponse<Map<String,String>> ping() { return ApiResponse.ok(Map.of("service","platform-service","version",version)); }
}
