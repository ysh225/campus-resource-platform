package edu.campus.repair;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.IOException;
import java.sql.Timestamp;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.UUID;
import java.util.Arrays;
import java.util.Comparator;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.core.io.ClassPathResource;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.core.io.support.PathMatchingResourcePatternResolver;
import org.springframework.dao.DataAccessException;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class RepairCommandMigrationTest {
    @Autowired JdbcTemplate db;

    @Test
    void upgradesCompletedAndUnfinishedV21CommandsWithoutInventingHistory() throws IOException {
        String schema = "migration_upgrade_" + UUID.randomUUID().toString().replace("-", "");
        db.execute("CREATE SCHEMA " + schema);
        db.execute("SET LOCAL search_path TO " + schema);
        db.execute("""
                CREATE TABLE repair_command (
                    order_id uuid NOT NULL,
                    operation text NOT NULL CHECK (operation IN ('START','ACCEPT','NOTIFY')),
                    actor text NOT NULL,
                    requested_at timestamptz NOT NULL,
                    rating smallint,
                    evaluation text,
                    application_ids uuid[] NOT NULL DEFAULT '{}',
                    completed_at timestamptz,
                    retry_at timestamptz NOT NULL DEFAULT now(),
                    PRIMARY KEY (order_id, operation),
                    CHECK ((operation='ACCEPT') = (rating IS NOT NULL)),
                    CHECK ((operation='ACCEPT') = (evaluation IS NOT NULL)),
                    CHECK (rating BETWEEN 1 AND 5)
                )
                """);
        db.execute("CREATE INDEX repair_command_ready ON repair_command(retry_at,order_id) WHERE completed_at IS NULL");
        UUID completed = UUID.randomUUID();
        UUID unfinished = UUID.randomUUID();
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at,rating,evaluation,completed_at)
                VALUES (?,'START','tech',?,NULL,NULL,?),(?,'ACCEPT','reporter',?,5,'ok',NULL)
                """, completed, Timestamp.from(Instant.parse("2029-01-01T00:00:00Z")),
                Timestamp.from(Instant.parse("2029-01-01T01:00:00Z")),
                unfinished, Timestamp.from(Instant.parse("2029-01-02T00:00:00Z")));

        var migration = new ClassPathResource("db/migration/V22__repair_command_recovery.sql")
                .getContentAsString(StandardCharsets.UTF_8);
        db.execute(migration);

        assertThat(db.queryForMap("SELECT * FROM repair_command WHERE order_id=? AND operation='START'", completed))
                .containsEntry("status", "SUCCEEDED")
                .containsEntry("ever_uncertain", false)
                .containsEntry("attempt_count", 0);
        assertThat(db.queryForMap("SELECT * FROM repair_command WHERE order_id=? AND operation='ACCEPT'", unfinished))
                .containsEntry("status", "UNCERTAIN")
                .containsEntry("ever_uncertain", true)
                .containsEntry("last_error_code", "LEGACY_OUTCOME_UNKNOWN")
                .containsEntry("attempt_count", 0);

        db.update("UPDATE repair_command SET completed_at=? WHERE order_id=? AND operation='ACCEPT'",
                Timestamp.from(Instant.parse("2029-01-03T00:00:00Z")), unfinished);
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='ACCEPT'
                """, String.class, unfinished)).isEqualTo("SUCCEEDED");

        UUID oldBinary = UUID.randomUUID();
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at)
                VALUES (?,'START','old-binary',?)
                """, oldBinary, Timestamp.from(Instant.parse("2029-01-04T00:00:00Z")));
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """, String.class, oldBinary)).isEqualTo("PENDING");
        db.update("UPDATE repair_command SET completed_at=? WHERE order_id=? AND operation='START'",
                Timestamp.from(Instant.parse("2029-01-04T00:01:00Z")), oldBinary);
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """, String.class, oldBinary)).isEqualTo("SUCCEEDED");

        UUID activeV22 = UUID.randomUUID();
        UUID terminalV22 = UUID.randomUUID();
        UUID exhaustedV22 = UUID.randomUUID();
        UUID overWindowV22 = UUID.randomUUID();
        Timestamp now = db.queryForObject("SELECT clock_timestamp()", Timestamp.class);
        db.update("""
                INSERT INTO repair_command(
                    order_id,operation,actor,requested_at,status,attempt_count,first_attempt_at,
                    last_attempt_at,ever_uncertain,retry_at)
                VALUES
                    (?,'START','tech',?,'UNCERTAIN',7,?,?,true,?),
                    (?,'START','tech',?,'NEEDS_REVIEW',3,?,?,true,?),
                    (?,'START','tech',?,'UNCERTAIN',20,?,?,true,?),
                    (?,'START','tech',?,'UNCERTAIN',1,?,?,true,?)
                """,
                activeV22, now, now, now, Timestamp.from(now.toInstant().plusSeconds(5)),
                terminalV22, now, now, now, now,
                exhaustedV22, now, now, now, Timestamp.from(now.toInstant().plusSeconds(3600)),
                overWindowV22, now, Timestamp.from(now.toInstant().minusSeconds(960)), now,
                Timestamp.from(now.toInstant().plusSeconds(3600)));
        db.execute(new ClassPathResource("db/migration/V23__repair_command_fencing.sql")
                .getContentAsString(StandardCharsets.UTF_8));

        assertThat(db.queryForMap("""
                SELECT fencing_token,lease_until,status FROM repair_command
                WHERE order_id=? AND operation='START'
                """, activeV22))
                .containsEntry("fencing_token", 7L)
                .containsEntry("lease_until", null)
                .containsEntry("status", "UNCERTAIN");
        assertThat(db.queryForMap("""
                SELECT fencing_token,retry_at FROM repair_command
                WHERE order_id=? AND operation='START'
                """, terminalV22).get("fencing_token")).isEqualTo(3L);
        assertThat(((Timestamp) db.queryForObject("""
                SELECT retry_at FROM repair_command WHERE order_id=? AND operation='START'
                """, Timestamp.class, terminalV22)).toInstant())
                .isAfter(Instant.parse("9000-01-01T00:00:00Z"));
        assertThat(db.queryForMap("""
                SELECT status,last_error_code,review_since FROM repair_command
                WHERE order_id=? AND operation='START'
                """, exhaustedV22))
                .containsEntry("status", "NEEDS_REVIEW")
                .containsEntry("last_error_code", "RETRY_EXHAUSTED");
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """, String.class, overWindowV22)).isEqualTo("NEEDS_REVIEW");
        UUID nonTerminal = UUID.randomUUID();
        db.update("""
                INSERT INTO repair_command(order_id,operation,actor,requested_at)
                VALUES (?,'START','old-binary',?)
                """, nonTerminal, now);
        db.update("UPDATE repair_command SET completed_at=clock_timestamp() WHERE order_id=? AND operation='START'",
                nonTerminal);
        assertThat(db.queryForObject("""
                SELECT status FROM repair_command WHERE order_id=? AND operation='START'
                """, String.class, nonTerminal)).isEqualTo("SUCCEEDED");
        assertThatThrownBy(() -> db.update("""
                UPDATE repair_command SET completed_at=clock_timestamp()
                WHERE order_id=? AND operation='START'
                """, terminalV22)).isInstanceOf(DataAccessException.class);
    }

    @Test
    void allMigrationsReplayInAFreshSchema() throws IOException {
        String schema = "migration_replay_" + UUID.randomUUID().toString().replace("-", "");
        db.execute("CREATE SCHEMA " + schema);
        db.execute("SET LOCAL search_path TO " + schema);
        var resources = new PathMatchingResourcePatternResolver()
                .getResources("classpath:db/migration/V*.sql");
        Arrays.sort(resources, Comparator.comparingInt(resource -> {
            String name = resource.getFilename();
            return Integer.parseInt(name.substring(1, name.indexOf("__")));
        }));
        assertThat(resources).hasSize(23);
        UUID waiting = UUID.randomUUID();
        for (var resource : resources) {
            if (resource.getFilename().startsWith("V24__")) {
                db.update("INSERT INTO seat_room(id,name,open_hour,close_hour) VALUES ('room','演示教室',8,22)");
                db.update("""
                        INSERT INTO identity_account VALUES ('student1','学生','CS','STUDENT','disabled'),
                                                            ('tech1','维修员','CS','STAFF','disabled')
                        """);
                db.update("""
                        INSERT INTO repair_order(id, room_id, room_name, reporter, technician,
                                                 description, status, reported_at, cycle)
                        SELECT ?, id, name, 'student1', 'tech1', '灯管故障', 'AWAITING_ACCEPTANCE',
                               '2026-12-15 02:00:00+00', 3 FROM seat_room LIMIT 1
                        """, waiting);
                db.update("""
                        INSERT INTO repair_step(order_id, action, actor, occurred_at, note)
                        VALUES (?, 'COMPLETED', 'tech1', '2026-12-15 03:00:00+00', '初次完工'),
                               (?, 'COMPLETED', 'tech1', '2026-12-15 05:00:00+00', '返修完工')
                        """, waiting, waiting);
            }
            db.execute(resource.getContentAsString(StandardCharsets.UTF_8));
        }
        assertThat(db.queryForObject("""
                SELECT deadline FROM repair_order WHERE id=? AND cycle=4
                AND status='AWAITING_ACCEPTANCE' AND rating IS NULL AND dispatcher_note IS NULL
                """, Timestamp.class, waiting).toInstant()).isEqualTo(Instant.parse("2026-12-16T05:00:00Z"));
        assertThat(db.queryForObject("SELECT to_regclass('repair_command')", String.class))
                .isEqualTo("repair_command");
        assertThat(db.queryForObject("""
                SELECT count(*) FROM information_schema.columns
                WHERE table_schema=? AND table_name='repair_command'
                  AND column_name IN ('status','attempt_count','ever_uncertain','review_since',
                                      'fencing_token','lease_until')
                """, Integer.class, schema)).isEqualTo(6);
        assertThat(db.queryForObject("""
                SELECT count(DISTINCT trigger_name) FROM information_schema.triggers
                WHERE trigger_schema=? AND event_object_table='repair_command'
                  AND trigger_name='repair_command_complete_sync'
                """, Integer.class, schema)).isEqualTo(1);
    }
}
