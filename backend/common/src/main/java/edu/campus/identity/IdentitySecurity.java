package edu.campus.identity;

import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.DispatcherType;
import jakarta.servlet.http.HttpServletResponse;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;
import org.springframework.http.MediaType;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.security.web.SecurityFilterChain;

@Configuration(proxyBeanMethods = false)
public class IdentitySecurity {
    @Bean
    PasswordEncoder passwordEncoder() {
        return new BCryptPasswordEncoder();
    }

    @Bean
    SecurityFilterChain campusSecurity(HttpSecurity http, IdentityAccounts accounts, ObjectMapper json)
            throws Exception {
        http.authorizeHttpRequests(auth -> auth
                .dispatcherTypeMatchers(DispatcherType.ERROR).permitAll()
                .requestMatchers(HttpMethod.GET, "/api/csrf", "/actuator/health", "/actuator/health/**").permitAll()
                .requestMatchers("/actuator/**").denyAll()
                .anyRequest().authenticated())
            .requestCache(cache -> cache.disable())
            .exceptionHandling(errors -> errors
                .authenticationEntryPoint((req, res, ex) ->
                    respond(res, json, 401, Map.of("message", "请先登录")))
                .accessDeniedHandler((req, res, ex) ->
                    respond(res, json, 403, Map.of("message", "请求未获授权，请刷新后重试"))))
            .formLogin(login -> login
                .loginProcessingUrl("/api/login")
                .successHandler((req, res, auth) ->
                    respond(res, json, 200, accounts.requireAccount(auth.getName())))
                .failureHandler((req, res, ex) ->
                    respond(res, json, 401, Map.of("message", "账号或密码错误")))
                .permitAll())
            .logout(logout -> logout.logoutUrl("/api/logout")
                .deleteCookies("SESSION", "JSESSIONID")
                .logoutSuccessHandler((req, res, auth) -> res.setStatus(204)));
        return http.build();
    }

    private static void respond(HttpServletResponse response, ObjectMapper json, int status, Object body)
            throws IOException {
        response.setStatus(status);
        response.setContentType(MediaType.APPLICATION_JSON_VALUE);
        response.setCharacterEncoding(StandardCharsets.UTF_8.name());
        json.writeValue(response.getOutputStream(), body);
    }
}
