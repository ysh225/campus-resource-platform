package edu.campus.audit;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.support.TransactionTemplate;
import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
@ActiveProfiles("test")
class AuditLogTest {
    @Autowired AuditLog audit;
    @Autowired TransactionTemplate tx;

    @Test void auditFollowsOutcomeOfBusinessTransaction() {
        String id=java.util.UUID.randomUUID().toString();
        tx.executeWithoutResult(t -> {
            audit.record("operator","CHANGED","TEST",id,"临时变更");
            assertEquals(1,audit.recent("TEST",id).size());
            t.setRollbackOnly();
        });
        assertTrue(audit.recent("TEST",id).isEmpty());
        tx.executeWithoutResult(t -> audit.record("operator","CONFIRMED","TEST",id,"确认"));
        var entries=audit.recent("TEST",id);
        assertEquals(1,entries.size());
        assertEquals("CONFIRMED",entries.getFirst().action());
        assertEquals("operator",entries.getFirst().actor());
    }
}
