package edu.campus.approval;

import edu.campus.contract.ApprovalNotices;
import edu.campus.identity.AccessRules;
import edu.campus.notification.Notifications;
import edu.campus.transport.InternalApiFailure;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.UUID;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class ApprovalRepairNotices implements ApprovalNotices {
    private record ApprovedUse(String applicant, String roomName, String reference) {}

    private final JdbcTemplate db;
    private final AccessRules access;
    private final Notifications notifications;

    ApprovalRepairNotices(JdbcTemplate db, AccessRules access, Notifications notifications) {
        this.db = db;
        this.access = access;
        this.notifications = notifications;
    }

    @Override
    @Transactional
    public void notifyAffected(String roomId, UUID ticket, String reference, String department,
                               List<UUID> applicationIds) {
        if (applicationIds.isEmpty()) return;
        var managers = access.usersWith("VENUE_APPROVE", roomId, department);
        for (UUID id : new LinkedHashSet<>(applicationIds)) {
            // A hold can be committed at M1 before M2 records the final acknowledgement.
            // The immutable snapshot also excludes uses approved after this repair was closed.
            var uses = db.query("""
                    SELECT applicant,room_name,reference FROM room_application WHERE id=? AND room_id=?
                    """, (r,n) -> new ApprovedUse(r.getString(1), r.getString(2), r.getString(3)), id, roomId);
            if (uses.isEmpty()) {
                throw new InternalApiFailure(
                        org.springframework.http.HttpStatus.CONFLICT,
                        "M2_APPLICATION_MISSING",
                        "通知关联的教室申请不存在");
            }
            var use = uses.getFirst();
            var recipients = new LinkedHashSet<>(managers);
            recipients.add(use.applicant());
            for (String username : recipients) {
                notifications.enqueue("M3:" + ticket + ":ROOM_APPLICATION:" + id, username,
                        "已批准的教室预约遇到维修", use.roomName() + " 已进入维修。原批准时段保留，请协调使用安排。申请单号 "
                                + use.reference() + "。维修工单 " + reference + "。");
            }
        }
    }
}
