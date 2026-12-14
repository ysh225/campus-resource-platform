package edu.campus.client.seat;

import edu.campus.contract.RoomDirectory;
import edu.campus.contract.SeatAllocations;
import edu.campus.transport.InternalHttp;
import java.time.Instant;
import java.util.List;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClient;

@Component
@ConditionalOnProperty(name="campus.seat.url")
public class SeatClient implements RoomDirectory, SeatAllocations {
    private static final String ROOMS = "/internal/seat/rooms";
    private static final String HOLDS = ROOMS + "/{room}/holds/{id}";
    private static final String REPAIRS = ROOMS + "/{room}/repairs/{id}";
    private static final ParameterizedTypeReference<List<RoomInfo>> ROOM_LIST = new ParameterizedTypeReference<>() {};
    private static final ParameterizedTypeReference<List<UUID>> APPLICATION_IDS = new ParameterizedTypeReference<>() {};
    private final RestClient http;

    public SeatClient(@Value("${campus.seat.url}") String baseUrl, @Value("${campus.internal.token}") String token) {
        this.http = InternalHttp.client(baseUrl, token);
    }

    @Override public List<RoomInfo> catalog() {
        return http.get().uri(ROOMS).retrieve().body(ROOM_LIST);
    }

    @Override public RoomInfo room(String roomId) {
        return http.get().uri(ROOMS + "/{room}", roomId).retrieve().body(RoomInfo.class);
    }

    @Override public void occupy(String roomId, UUID application, Instant start, Instant end, String department,
                                 String reference, Instant deadline, UUID attemptId) {
        http.put().uri(HOLDS, roomId, application).body(new Hold(start, end, department, reference, deadline, attemptId))
                .retrieve().toBodilessEntity();
    }

    @Override public void release(String roomId, UUID application) {
        http.delete().uri(HOLDS, roomId, application).retrieve().toBodilessEntity();
    }

    @Override public List<UUID> startRepair(String roomId, UUID ticket, String actor, String reference) {
        return http.put().uri(REPAIRS, roomId, ticket).body(new RepairStart(actor, reference))
                .retrieve().body(APPLICATION_IDS);
    }

    @Override public void releaseRepair(String roomId, UUID ticket, String actor) {
        http.put().uri(REPAIRS + "/release", roomId, ticket).body(new RepairRelease(actor))
                .retrieve().toBodilessEntity();
    }

    @Override public RepairReceipt repairReceipt(String roomId, UUID ticket) {
        return http.get().uri(REPAIRS + "/receipt", roomId, ticket)
                .retrieve().body(RepairReceipt.class);
    }
}
