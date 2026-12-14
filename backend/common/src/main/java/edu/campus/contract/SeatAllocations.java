package edu.campus.contract;

import java.time.Instant;
import java.util.List;
import java.util.UUID;

/** Cross-service commands keyed by the owning application or work order. */
public interface SeatAllocations {
    record Hold(Instant start, Instant end, String applicantDepartment, String reference,
                Instant deadline, UUID attemptId) {}
    record RepairStart(String actor, String reference) {}
    record RepairRelease(String actor) {}
    record RepairReceipt(UUID ticketId, String roomId, String blockRoomId, boolean exists,
                         Instant blockedAt, Instant releasedAt, List<UUID> applicationIds,
                         boolean fencingActive) {}

    void occupy(String roomId, UUID application, Instant start, Instant end, String applicantDepartment,
                String reference, Instant deadline, UUID attemptId);
    void release(String roomId, UUID application);

    /** Active, unexpired whole-room applications captured when the work order first blocked the room. */
    List<UUID> startRepair(String roomId, UUID ticket, String actor, String reference);
    void releaseRepair(String roomId, UUID ticket, String actor);
    RepairReceipt repairReceipt(String roomId, UUID ticket);
}
