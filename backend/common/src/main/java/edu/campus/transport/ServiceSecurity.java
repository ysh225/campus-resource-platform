package edu.campus.transport;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.annotation.Order;
import org.springframework.security.authorization.AuthorizationDecision;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.annotation.web.configurers.AbstractHttpConfigurer;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.web.SecurityFilterChain;

@Configuration(proxyBeanMethods = false)
public class ServiceSecurity {
    @Bean
    @Order(1)
    SecurityFilterChain internalApi(HttpSecurity http, @Value("${campus.internal.token}") String token) throws Exception {
        if (token.isBlank()) throw new IllegalStateException("Missing service credential");
        byte[] expected = token.getBytes(StandardCharsets.UTF_8);
        return http.securityMatcher("/internal/**")
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .requestCache(AbstractHttpConfigurer::disable)
                .csrf(AbstractHttpConfigurer::disable)
                .authorizeHttpRequests(a -> a.anyRequest().access((authentication, context) -> {
                    String supplied = context.getRequest().getHeader(InternalHttp.TOKEN_HEADER);
                    return new AuthorizationDecision(supplied != null &&
                            MessageDigest.isEqual(expected, supplied.getBytes(StandardCharsets.UTF_8)));
                })).build();
    }
}
