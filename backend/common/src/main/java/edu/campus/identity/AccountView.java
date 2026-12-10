package edu.campus.identity;

import java.util.List;

public record AccountView(
        String username,
        String displayName,
        String department,
        String role,
        List<String> permissions) {}
