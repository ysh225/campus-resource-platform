package edu.campus.m2.security;

import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Service;

/** Resource ownership and department arguments MUST come from server-loaded records. */
@Service
public class M2Authorization {
    public static final String APPLY = "m2:application:apply";
    public static final String REVIEW = "m2:approval:review";

    public CurrentUser currentUser() {
        var authentication = SecurityContextHolder.getContext().getAuthentication();
        if (authentication == null || !(authentication.getPrincipal() instanceof CurrentUser user)) {
            throw AccessProblem.unauthorized();
        }
        return user;
    }

    public boolean canApply(CurrentUser user) { return user.permissions().contains(APPLY); }
    public boolean canReview(CurrentUser user) {
        return user.permissions().contains(REVIEW) && !user.approvalDepartmentIds().isEmpty();
    }

    public CurrentUser requireApplicant() {
        CurrentUser user = currentUser();
        if (!canApply(user)) throw AccessProblem.forbidden();
        return user;
    }

    public void requireOwner(String ownerUserId) {
        if (ownerUserId == null || !currentUser().userId().equals(ownerUserId)) throw AccessProblem.forbidden();
    }

    public void requireReadable(String ownerUserId, String resourceDepartmentId) {
        CurrentUser user = currentUser();
        if (ownerUserId != null && user.userId().equals(ownerUserId)) return;
        if (!inReviewScope(user, resourceDepartmentId)) throw AccessProblem.forbidden();
    }

    public void requireApprover(String ownerUserId, String resourceDepartmentId) {
        CurrentUser user = currentUser();
        // No self approval; the later workflow must additionally check the active step.
        if (ownerUserId == null || user.userId().equals(ownerUserId)
                || !inReviewScope(user, resourceDepartmentId)) throw AccessProblem.forbidden();
    }

    private boolean inReviewScope(CurrentUser user, String departmentId) {
        return departmentId != null && canReview(user) && user.approvalDepartmentIds().contains(departmentId);
    }
}
