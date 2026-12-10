package edu.campus.approval;

import edu.campus.contract.ApprovalNotices;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.*;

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
}
