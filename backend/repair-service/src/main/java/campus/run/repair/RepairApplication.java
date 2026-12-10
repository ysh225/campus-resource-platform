package campus.run.repair;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@EnableScheduling
@SpringBootApplication(scanBasePackages = {"campus.run.repair", "edu.campus.repair", "edu.campus.time", "edu.campus.identity", "edu.campus.audit", "edu.campus.notification", "edu.campus.transport", "edu.campus.client.seat", "edu.campus.client.approval"})
public class RepairApplication {
    public static void main(String[] args) {
        SpringApplication.run(RepairApplication.class, args);
    }
}
