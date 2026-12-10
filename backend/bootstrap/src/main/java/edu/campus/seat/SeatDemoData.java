package edu.campus.seat;

import javax.sql.DataSource;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.context.annotation.Profile;
import org.springframework.core.annotation.Order;
import org.springframework.core.env.Environment;
import org.springframework.core.io.ClassPathResource;
import org.springframework.jdbc.datasource.init.ResourceDatabasePopulator;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

@Component
@Profile("local")
@Order(10)
public class SeatDemoData implements ApplicationRunner {
    private final DataSource dataSource;
    private final Environment environment;

    SeatDemoData(DataSource dataSource, Environment environment) {
        this.dataSource = dataSource;
        this.environment = environment;
    }

    @Override
    @Transactional
    public void run(ApplicationArguments args) {
        if (!environment.getProperty("CAMPUS_DEMO_PASSWORD", "").isBlank()) {
            var seed = new ResourceDatabasePopulator(
                    new ClassPathResource("demo/seat-catalog.sql"),
                    new ClassPathResource("demo/upgrade-demo-rooms.sql"));
            seed.execute(dataSource);
        }
    }
}
