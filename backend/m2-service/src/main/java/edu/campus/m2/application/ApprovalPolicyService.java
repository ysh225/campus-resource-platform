package edu.campus.m2.application;

import edu.campus.m2.room.RoomCatalog;
import edu.campus.m2.room.RoomService;
import edu.campus.m2.room.RoomProblem;
import edu.campus.m2.security.CurrentUser;
import edu.campus.m2.security.M2Authorization;
import java.util.HashSet;
import java.util.List;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
@Transactional(readOnly = true)
public class ApprovalPolicyService {
    public record Step(int stepNumber, String name, String approverId, String approverName, int timeoutMinutes) {}
    public record Policy(String policyId, int version, String name, String departmentId,
                         int totalTimeoutMinutes, int approvalCutoffMinutes, List<Step> steps) {}
    private final JdbcTemplate jdbc;
    private final RoomService rooms;
    private final M2Authorization authorization;
    public ApprovalPolicyService(JdbcTemplate jdbc, RoomService rooms, M2Authorization authorization) {
        this.jdbc = jdbc; this.rooms = rooms; this.authorization = authorization;
    }
    public Policy preview(String roomId) {
        RoomCatalog.Room room = rooms.requireApplicationRoom(roomId);
        if (!room.enabled()) throw new RoomProblem(409, "ROOM_DISABLED", "教室已停用");
        return resolve(room.departmentId(), authorization.currentUser());
    }
    public Policy resolve(String department, CurrentUser applicant) {
        var policies = jdbc.query("""
                SELECT p.* FROM m2_approval_route r JOIN m2_approval_policy p ON p.id = r.policy_id
                WHERE r.department_id = ? AND p.department_id = r.department_id AND p.enabled = TRUE
                """, (rs, row) -> new Policy(rs.getString("id"), rs.getInt("version"), rs.getString("name"),
                rs.getString("department_id"), rs.getInt("total_timeout_minutes"), rs.getInt("approval_cutoff_minutes"), List.of()), department);
        if (policies.isEmpty()) throw ApplicationProblem.conflict("APPROVAL_POLICY_NOT_CONFIGURED", "教室所属院系尚未配置可用审批流程");
        Policy policy = policies.getFirst();
        List<Step> steps = jdbc.query("""
                SELECT s.*, u.display_name, u.enabled AS user_enabled
                FROM m2_approval_policy_step s LEFT JOIN m2_local_user u ON u.id = s.approver_id
                WHERE s.policy_id = ? ORDER BY s.step_number
                """, (rs, row) -> {
            String approver = rs.getString("approver_id");
            if (rs.getString("display_name") == null || !rs.getBoolean("user_enabled")
                    || approver.equals(applicant.userId())) throw invalid();
            return new Step(rs.getInt("step_number"), rs.getString("name"), approver,
                    rs.getString("display_name"), rs.getInt("timeout_minutes"));
        }, policy.policyId());
        if (steps.isEmpty() || steps.size() > 10) throw invalid();
        HashSet<String> assignees = new HashSet<>();
        for (int i = 0; i < steps.size(); i++) {
            Step step = steps.get(i);
            Integer grants = jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_permission WHERE user_id = ? AND permission = ?",
                    Integer.class, step.approverId(), M2Authorization.REVIEW);
            Integer scope = jdbc.queryForObject("SELECT COUNT(*) FROM m2_local_approval_scope WHERE user_id = ? AND department_id = ?",
                    Integer.class, step.approverId(), department);
            if (step.stepNumber() != i + 1 || !assignees.add(step.approverId()) || grants == null || grants != 1 || scope == null || scope != 1) {
                throw invalid();
            }
        }
        return new Policy(policy.policyId(), policy.version(), policy.name(), department,
                policy.totalTimeoutMinutes(), policy.approvalCutoffMinutes(), List.copyOf(steps));
    }
    private ApplicationProblem invalid() {
        return ApplicationProblem.conflict("APPROVAL_POLICY_INVALID", "审批流程环节或人员配置不可用（不得自审、缺少权限或超出范围）");
    }
}
