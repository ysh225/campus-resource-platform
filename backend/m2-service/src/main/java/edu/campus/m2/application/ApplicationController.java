package edu.campus.m2.application;

import edu.campus.common.ApiResponse;
import org.springframework.http.CacheControl;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/m2")
public class ApplicationController {
    private final ApprovalPolicyService policies;
    private final ApplicationSubmissionService submissions;
    public ApplicationController(ApprovalPolicyService policies, ApplicationSubmissionService submissions) {
        this.policies = policies; this.submissions = submissions;
    }
    @GetMapping("/rooms/{roomId}/approval-flow")
    public ResponseEntity<?> flow(@PathVariable String roomId) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(ApiResponse.ok(policies.preview(roomId)));
    }
    @PostMapping("/applications")
    public ResponseEntity<?> submit(@RequestHeader("Idempotency-Key") String key, @RequestBody ApplicationSubmissionService.Request request) {
        var outcome = submissions.submit(key, request);
        return ResponseEntity.status(outcome.replayed() ? 200 : 201).cacheControl(CacheControl.noStore())
                .header("Idempotency-Replayed", Boolean.toString(outcome.replayed())).body(ApiResponse.ok(outcome.receipt()));
    }
}
