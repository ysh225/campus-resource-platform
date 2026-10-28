package edu.campus.m2;
import edu.campus.common.ApiResponse;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
@RestControllerAdvice
public class ErrorHandler {
 @ExceptionHandler(edu.campus.m2.application.ApplicationProblem.class)
 ResponseEntity<ApiResponse<Void>> application(edu.campus.m2.application.ApplicationProblem ex) {
  return ResponseEntity.status(ex.status()).body(new ApiResponse<>(ex.code(),ex.getMessage(),null));
 }
 @ExceptionHandler(edu.campus.m2.room.RoomProblem.class)
 ResponseEntity<ApiResponse<Void>> room(edu.campus.m2.room.RoomProblem ex) {
  return ResponseEntity.status(ex.status()).body(new ApiResponse<>(ex.code(),ex.getMessage(),null));
 }
 @ExceptionHandler({org.springframework.web.method.annotation.MethodArgumentTypeMismatchException.class,
                   org.springframework.web.bind.MissingServletRequestParameterException.class,
                   org.springframework.web.bind.MissingRequestHeaderException.class})
 ResponseEntity<ApiResponse<Void>> query(Exception ex) {
  return ResponseEntity.badRequest().body(new ApiResponse<>("INVALID_ARGUMENT","查询参数格式不正确",null));
 }
 @ExceptionHandler(edu.campus.m2.security.AccessProblem.class)
 ResponseEntity<ApiResponse<Void>> access(edu.campus.m2.security.AccessProblem ex) {
  return ResponseEntity.status(ex.status()).body(new ApiResponse<>(ex.code(),ex.getMessage(),null));
 }
 @ExceptionHandler(org.springframework.http.converter.HttpMessageNotReadableException.class)
 ResponseEntity<ApiResponse<Void>> invalidJson(Exception ex) {
  return ResponseEntity.badRequest().body(new ApiResponse<>("INVALID_ARGUMENT","请求JSON格式不正确",null));
 }
 @ExceptionHandler(org.springframework.web.client.RestClientException.class)
 ResponseEntity<ApiResponse<Void>> unavailable(Exception ex) {
  return ResponseEntity.status(503).body(new ApiResponse<>("DEPENDENCY_UNAVAILABLE","依赖服务暂不可用",null));
 }
}
