package campus.run.bootstrap;

import edu.campus.identity.LocalAccounts;
import edu.campus.identity.LocalStaff;
import edu.campus.notification.DemoMailContacts;
import edu.campus.seat.SeatDemoData;
import org.springframework.boot.WebApplicationType;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.builder.SpringApplicationBuilder;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;

@SpringBootApplication
@Import({LocalAccounts.class, LocalStaff.class, SeatDemoData.class, DemoMailContacts.class})
public class SchemaApplication {
    @Bean
    PasswordEncoder passwordEncoder() { return new BCryptPasswordEncoder(); }

    public static void main(String[] args) {
        try (var context = new SpringApplicationBuilder(SchemaApplication.class)
                .web(WebApplicationType.NONE).run(args)) {
            // Spring has completed Flyway and all ordered fixture loaders.
        }
    }
}
