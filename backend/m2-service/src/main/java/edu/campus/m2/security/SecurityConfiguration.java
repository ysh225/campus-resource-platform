package edu.campus.m2.security;

import com.fasterxml.jackson.databind.ObjectMapper;
import edu.campus.common.ApiResponse;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.DispatcherType;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import java.io.IOException;
import java.time.Clock;
import java.util.List;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.MediaType;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.annotation.web.configurers.AbstractHttpConfigurer;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter;
import org.springframework.web.filter.OncePerRequestFilter;

@Configuration
public class SecurityConfiguration {
    @Bean Clock identityClock() { return Clock.systemUTC(); }
    @Bean PasswordEncoder passwordEncoder() { return new BCryptPasswordEncoder(12); }

    @Bean
    SecurityFilterChain m2Security(HttpSecurity http, IdentityProvider identities, ObjectMapper json) throws Exception {
        http.csrf(AbstractHttpConfigurer::disable)
                .formLogin(AbstractHttpConfigurer::disable)
                .httpBasic(AbstractHttpConfigurer::disable)
                .logout(AbstractHttpConfigurer::disable)
                .requestCache(AbstractHttpConfigurer::disable)
                .sessionManagement(session -> session.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .authorizeHttpRequests(auth -> auth
                        .dispatcherTypeMatchers(DispatcherType.ERROR).permitAll()
                        .requestMatchers("/api/m2/auth/login", "/api/m2/ping", "/api/m2/integration-check",
                                "/actuator/health", "/actuator/info").permitAll()
                        .requestMatchers("/api/m2/**").authenticated()
                        .anyRequest().denyAll())
                .exceptionHandling(errors -> errors
                        .authenticationEntryPoint((request, response, error) ->
                                writeProblem(response, json, AccessProblem.unauthorized()))
                        .accessDeniedHandler((request, response, error) ->
                                writeProblem(response, json, AccessProblem.forbidden())))
                .addFilterBefore(new BearerFilter(identities, json), UsernamePasswordAuthenticationFilter.class);
        return http.build();
    }

    private static void writeProblem(HttpServletResponse response, ObjectMapper json, AccessProblem problem)
            throws IOException {
        response.setStatus(problem.status());
        response.setContentType(MediaType.APPLICATION_JSON_VALUE);
        response.setCharacterEncoding("UTF-8");
        response.setHeader("Cache-Control", "no-store");
        json.writeValue(response.getOutputStream(), new ApiResponse<>(problem.code(), problem.getMessage(), null));
    }

    private static class BearerFilter extends OncePerRequestFilter {
        private final IdentityProvider identities;
        private final ObjectMapper json;
        BearerFilter(IdentityProvider identities, ObjectMapper json) { this.identities = identities; this.json = json; }

        @Override
        protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
                throws ServletException, IOException {
            // Login must also work when a client still holds an expired token.
            String path = request.getRequestURI().substring(request.getContextPath().length());
            if ("/api/m2/auth/login".equals(path)) {
                chain.doFilter(request, response);
                return;
            }
            String header = request.getHeader("Authorization");
            if (header != null) {
                var user = header.regionMatches(true, 0, "Bearer ", 0, 7)
                        ? identities.authenticate(header.substring(7)) : java.util.Optional.<CurrentUser>empty();
                if (user.isEmpty()) {
                    writeProblem(response, json, AccessProblem.unauthorized());
                    return;
                }
                var authentication = new UsernamePasswordAuthenticationToken(user.get(), null, List.of());
                SecurityContextHolder.getContext().setAuthentication(authentication);
            }
            chain.doFilter(request, response);
        }
    }
}
