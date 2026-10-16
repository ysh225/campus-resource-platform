package edu.campus.platform;
import edu.campus.common.ApiResponse;
import java.time.Instant;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import org.springframework.context.annotation.Profile;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
/** Local development only. Replace with persisted users, password hashing and verified RBAC before business APIs. */
@Profile("dev")
@RestController
@RequestMapping("/api/platform/auth")
public class DevAuthController {
 record Login(String username,String password) {}
 record Session(String username,Instant expiresAt) {}
 private final Map<String,Session> sessions=new ConcurrentHashMap<>();
 @PostMapping("/login")
 public ResponseEntity<?> login(@RequestBody Login request) {
  if (!"student".equals(request.username()) || !"student-dev".equals(request.password())) return unauthorized();
  sessions.entrySet().removeIf(e->e.getValue().expiresAt().isBefore(Instant.now()));
  String token=UUID.randomUUID().toString();
  sessions.put(token,new Session(request.username(),Instant.now().plusSeconds(3600)));
  return ResponseEntity.ok(ApiResponse.ok(Map.of("token",token,"expiresIn",3600)));
 }
 @GetMapping("/me")
 public ResponseEntity<?> me(@RequestHeader(value="Authorization",defaultValue="") String auth) {
  Session session=sessions.get(auth.startsWith("Bearer ")?auth.substring(7):"");
  if(session==null || !session.expiresAt().isAfter(Instant.now())) return unauthorized();
  return ResponseEntity.ok(ApiResponse.ok(Map.of("username",session.username(),"roles",List.of("STUDENT"),"permissions",List.of("demo:read"))));
 }
 @PostMapping("/logout")
 public ApiResponse<Object> logout(@RequestHeader(value="Authorization",defaultValue="") String auth) {
  if(auth.startsWith("Bearer ")) sessions.remove(auth.substring(7));
  return ApiResponse.ok(null);
 }
 private ResponseEntity<?> unauthorized() { return ResponseEntity.status(401).body(new ApiResponse<>("UNAUTHORIZED","请登录或检查凭据",null)); }
}
