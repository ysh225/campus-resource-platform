package edu.campus.approval;

import edu.campus.contract.ApprovalNotices;
import edu.campus.transport.InternalApiFailure;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/internal/approval/repair-notices")
class RepairNoticeController {
    private final ApprovalNotices notices;

    RepairNoticeController(ApprovalNotices notices) {
        this.notices = notices;
    }

    @PutMapping("/{ticket}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void notify(@PathVariable UUID ticket, @RequestBody ApprovalNotices.AffectedRoom room) {
        notices.notifyAffected(room.roomId(), ticket, room.reference(), room.department(), room.applicationIds());
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String,String>> error(ResponseStatusException failure) {
        String code = failure instanceof InternalApiFailure internal
                ? internal.code()
                : "M2_INTERNAL_REQUEST_REJECTED";
        Map<String,String> body = new LinkedHashMap<>();
        body.put("code", code);
        body.put("message", failure.getReason() == null ? "Approval request rejected" : failure.getReason());
        return ResponseEntity.status(failure.getStatusCode()).body(body);
    }
}
