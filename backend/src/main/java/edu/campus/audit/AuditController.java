package edu.campus.audit;

import edu.campus.identity.AccessRules;
import java.security.Principal;
import java.util.List;
import org.springframework.web.bind.annotation.*;

@RestController
class AuditController {
    private final AuditLog log;
    private final AccessRules access;
    AuditController(AuditLog log, AccessRules access) { this.log = log; this.access = access; }

    @GetMapping("/api/audit")
    List<AuditLog.Entry> entries(Principal actor, @RequestParam(required=false) String type,
                                @RequestParam(required=false) String id) {
        access.require(actor.getName(), "AUDIT_READ", null, null);
        return log.recent(type, id);
    }
}
