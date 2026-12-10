package edu.campus.identity;

import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.security.core.userdetails.User;
import org.springframework.security.core.userdetails.UserDetails;
import org.springframework.security.core.userdetails.UserDetailsService;
import org.springframework.security.core.userdetails.UsernameNotFoundException;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

@Service
public class IdentityAccounts implements UserDetailsService {
    private final JdbcTemplate jdbc;

    private final AccessRules access;

    public IdentityAccounts(JdbcTemplate jdbc, AccessRules access) {
        this.access = access;
        this.jdbc = jdbc;
    }

    @Override
    public UserDetails loadUserByUsername(String username) {
        try {
            return jdbc.queryForObject("""
                SELECT username, password_hash, role FROM identity_account WHERE username = ?
                """, (rs, index) -> User.withUsername(rs.getString("username"))
                    .password(rs.getString("password_hash"))
                    .roles(rs.getString("role"))
                    .build(), username);
        } catch (EmptyResultDataAccessException ex) {
            throw new UsernameNotFoundException("账号不存在", ex);
        }
    }

    public AccountView requireAccount(String username) {
        try {
            return jdbc.queryForObject("""
                SELECT username, display_name, department, role FROM identity_account WHERE username = ?
                """, (rs, index) -> new AccountView(rs.getString("username"), rs.getString("display_name"),
                    rs.getString("department"), rs.getString("role"), access.permissions(username)), username);
        } catch (EmptyResultDataAccessException ex) {
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED, "请重新登录", ex);
        }
    }
}
