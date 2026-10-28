package edu.campus.m2.security;

import edu.campus.common.ApiResponse;
import java.util.Set;
import org.springframework.http.CacheControl;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/m2")
public class IdentityController {
    public record LoginRequest(String username, String password) {}
    public record Eligibility(boolean eligibleToApply, String ineligibilityReason, String departmentId,
                              boolean canApprove, Set<String> approvalDepartmentIds) {}
    private final LocalIdentityService identities;
    private final M2Authorization authorization;

    public IdentityController(LocalIdentityService identities, M2Authorization authorization) {
        this.identities = identities;
        this.authorization = authorization;
    }

    @PostMapping("/auth/login")
    public ResponseEntity<?> login(@RequestBody LoginRequest request) {
        if (request == null) throw AccessProblem.invalidRequest();
        return result(identities.login(request.username(), request.password()));
    }

    @GetMapping("/auth/me")
    public ResponseEntity<?> me() { return result(authorization.currentUser()); }

    @PostMapping("/auth/logout")
    public ResponseEntity<?> logout(@RequestHeader("Authorization") String header) {
        identities.logout(header.substring(7));
        return result(null);
    }

    @GetMapping("/eligibility")
    public ResponseEntity<?> eligibility() {
        CurrentUser user = authorization.currentUser();
        boolean eligible = authorization.canApply(user);
        return result(new Eligibility(eligible, eligible ? null : "MISSING_APPLICATION_PERMISSION", user.departmentId(),
                authorization.canReview(user), user.approvalDepartmentIds()));
    }

    private ResponseEntity<?> result(Object data) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(ApiResponse.ok(data));
    }
}
