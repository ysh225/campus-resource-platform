package edu.campus.notification;

import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name="campus.jobs.enabled", havingValue="true", matchIfMissing=true)
class MailWorker {
    private final MailDelivery delivery;
    MailWorker(MailDelivery delivery) { this.delivery = delivery; }

    @Scheduled(fixedDelayString="${campus.mail.poll-ms:5000}")
    void poll() {
        for (int i=0; i<25; i++) {
            if (!delivery.deliverNext()) return;
        }
    }
}
