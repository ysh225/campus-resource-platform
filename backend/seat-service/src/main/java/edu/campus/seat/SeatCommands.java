package edu.campus.seat;

import edu.campus.contract.SeatAllocations;
import java.time.Instant;
import java.util.List;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

@Service
public class SeatCommands implements SeatAllocations {
    private final RoomOccupancy rooms;
    private final RoomRepairs repairs;

    public SeatCommands(RoomOccupancy rooms, RoomRepairs repairs) {
        this.rooms = rooms;
        this.repairs = repairs;
    }

    @Override public void occupy(String roomId, UUID application, Instant start, Instant end, String department,
                                 String reference, Instant deadline, UUID attemptId) {
        if (start == null || end == null || deadline == null || attemptId == null || reference == null || reference.isBlank()) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "申请占用命令缺少时段、截止时间或业务单号");
        }
        // Return the rejection to the caller only after its receipt has been committed.
        String rejection = rooms.decideHold(roomId, application, new Hold(start,end,department,reference,deadline,attemptId));
        if (rejection != null) throw new ResponseStatusException(HttpStatus.CONFLICT, rejection);
    }

    @Override public void release(String roomId, UUID application) {
        rooms.release(roomId, application);
    }

    @Override public List<UUID> startRepair(String roomId, UUID ticket, String actor, String reference) {
        return repairs.start(roomId, ticket, actor, reference);
    }

    @Override public void releaseRepair(String roomId, UUID ticket, String actor) {
        repairs.release(roomId, ticket, actor);
    }

    @Override public RepairReceipt repairReceipt(String roomId, UUID ticket) {
        return repairs.receipt(roomId, ticket);
    }
}
