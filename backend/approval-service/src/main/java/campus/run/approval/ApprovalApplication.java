package campus.run.approval;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@EnableScheduling
@SpringBootApplication(scanBasePackages = {"campus.run.approval", "edu.campus.approval", "edu.campus.time", "edu.campus.identity", "edu.campus.audit", "edu.campus.notification", "edu.campus.transport", "edu.campus.client.seat"})
public class ApprovalApplication {
    public static void main(String[] args) {
        SpringApplication.run(ApprovalApplication.class, args);
    }
}
