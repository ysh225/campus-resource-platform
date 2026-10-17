package edu.campus.m1;
import edu.campus.common.ApiResponse;
import java.util.Map;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.*;
@RestController
@RequestMapping("/api/m1")
public class SystemController {
 private final String version;
 public SystemController(@Value("${campus.version}") String version) { this.version=version; }
 @GetMapping("/ping")
 public ApiResponse<Map<String,String>> ping() { return ApiResponse.ok(Map.of("service","m1-service","version",version)); }
}
