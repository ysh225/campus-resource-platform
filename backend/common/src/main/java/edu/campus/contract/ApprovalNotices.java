package edu.campus.contract;

import java.util.List;
import java.util.UUID;

/** M1 captures the affected application IDs when it installs a repair block. */
public interface ApprovalNotices {
    record AffectedRoom(String roomId, String reference, String department, List<UUID> applicationIds) {}

    void notifyAffected(String roomId, UUID ticket, String reference, String department, List<UUID> applicationIds);
}
