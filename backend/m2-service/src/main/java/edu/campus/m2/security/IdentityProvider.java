package edu.campus.m2.security;

import java.util.Optional;

/** Replace this boundary when unified authentication is integrated. */
public interface IdentityProvider {
    Optional<CurrentUser> authenticate(String bearerToken);
}
