package edu.campus.platform;
import edu.campus.common.ApiResponse;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
@RestControllerAdvice
public class ErrorHandler {
 @ExceptionHandler(org.springframework.web.client.RestClientException.class)
 ResponseEntity<ApiResponse<Void>> unavailable(Exception ex) {
  return ResponseEntity.status(503).body(new ApiResponse<>("DEPENDENCY_UNAVAILABLE","依赖服务暂不可用",null));
 }
}
