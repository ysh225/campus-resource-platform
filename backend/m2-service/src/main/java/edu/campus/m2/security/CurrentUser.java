package edu.campus.m2.security;

import java.util.Set;

/** Trusted identity, constructed by the server, never bound from a request body. */
public record CurrentUser(String userId, String username, String displayName, String departmentId,
                          Set<String> permissions, Set<String> approvalDepartmentIds) {
    public CurrentUser {
        permissions = Set.copyOf(permissions);
        approvalDepartmentIds = Set.copyOf(approvalDepartmentIds);
    }
}
