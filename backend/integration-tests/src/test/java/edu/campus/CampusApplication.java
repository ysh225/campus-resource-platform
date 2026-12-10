package edu.campus;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@EnableScheduling
@SpringBootApplication(scanBasePackages = {"edu.campus.seat", "edu.campus.repair", "edu.campus.approval",
        "edu.campus.audit", "edu.campus.identity", "edu.campus.notification", "edu.campus.time"})
public class CampusApplication {
    public static void main(String[] args) {
        SpringApplication.run(CampusApplication.class, args);
    }
}
