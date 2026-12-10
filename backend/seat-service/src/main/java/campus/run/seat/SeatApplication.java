package campus.run.seat;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@EnableScheduling
@SpringBootApplication(scanBasePackages = {"campus.run.seat", "edu.campus.seat", "edu.campus.time", "edu.campus.identity", "edu.campus.audit", "edu.campus.notification", "edu.campus.transport"})
public class SeatApplication {
    public static void main(String[] args) {
        SpringApplication.run(SeatApplication.class, args);
    }
}
