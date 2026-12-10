package edu.campus.identity;

import java.security.Principal;
import java.util.Map;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class IdentityController {
    private final IdentityAccounts accounts;

    public IdentityController(IdentityAccounts accounts) {
        this.accounts = accounts;
    }

    @GetMapping("/api/me")
    public AccountView me(Principal user) {
        return accounts.requireAccount(user.getName());
    }

    @GetMapping("/api/csrf")
    public Map<String, String> csrf(CsrfToken csrf) {
        return Map.of("token", csrf.getToken(), "headerName", csrf.getHeaderName());
    }
}
