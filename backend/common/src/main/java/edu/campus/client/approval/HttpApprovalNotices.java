package edu.campus.client.approval;

import edu.campus.contract.ApprovalNotices;
import edu.campus.transport.InternalHttp;
import java.util.List;
import java.util.UUID;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClient;

@Component
public class HttpApprovalNotices implements ApprovalNotices {
    private final RestClient client;

    public HttpApprovalNotices(@Value("${campus.approval.url}") String url,
                              @Value("${campus.internal.token}") String token) {
        this.client = InternalHttp.client(url, token);
    }

    @Override
    public void notifyAffected(String roomId, UUID ticket, String reference, String department, List<UUID> applicationIds) {
        client.put().uri("/internal/approval/repair-notices/{ticket}", ticket)
                .body(new AffectedRoom(roomId, reference, department, applicationIds)).retrieve().toBodilessEntity();
    }
}
