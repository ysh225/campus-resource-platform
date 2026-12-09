package edu.campus.seat;

import java.util.List;
import javax.sql.DataSource;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.transaction.annotation.Transactional;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

@SpringBootTest
@ActiveProfiles("test")
@Transactional
class DemoRoomDirectoryTest {
    @Autowired JdbcTemplate db;
    @Autowired DataSource dataSource;
    private SeatDemoData demo;

    @BeforeEach
    void setup() {
        db.update("""
                INSERT INTO identity_account(username, display_name, department, role, password_hash)
                VALUES ('admin','管理员','CS','ROOM_ADMIN','disabled') ON CONFLICT DO NOTHING
                """);
        demo = new SeatDemoData(dataSource, new MockEnvironment().withProperty("CAMPUS_DEMO_PASSWORD", "test"));
    }

    @Test
    void sampleRoomsUseThreeBuildingsAndKeepSeatIdsOnRestart() {
        demo.run(null);
        demo.run(null);
        assertEquals(List.of("图书馆", "教学楼A", "教学楼B"), db.queryForList("""
                SELECT DISTINCT building COLLATE "C" AS building_name FROM seat_room
                WHERE id IN ('library','lib-reading','cs-lab','cs-discussion','a-study-1','a-study-2',
                             'a-study-3','a-study-4','b-study','b-seminar')
                ORDER BY building_name
                """, String.class));
        assertEquals("教学楼B", db.queryForObject("SELECT building FROM seat_room WHERE id='cs-lab'", String.class));
        assertEquals("cs-lab", db.queryForObject("SELECT room_id FROM seat_catalog WHERE id='cs-1'", String.class));
        assertEquals("library", db.queryForObject("SELECT room_id FROM seat_catalog WHERE id='lib-1'", String.class));
    }

    @Test
    void oldDemoSuffixesAreRecognizedOnlyOnTheMatchingRoleAndApplication() {
        db.update("INSERT INTO seat_building(name) VALUES ('教学楼B') ON CONFLICT DO NOTHING");
        db.update("""
                INSERT INTO seat_room(id,name,open_hour,close_hour,building,floor,room_number) VALUES
                ('ui-cc32fb','联合研讨室',8,22,'教学楼B',4,'419'),
                ('ui-m2-cc32fb','协作研讨室',8,22,'教学楼B',3,'319')
                """);
        db.update("INSERT INTO access_role(name) VALUES ('研讨室查验 cc32fb'), ('志愿者 cc32fb')");
        db.update("""
                INSERT INTO identity_account(username,display_name,department,role,password_hash)
                VALUES ('applicant','教学秘书','CS','STAFF','disabled') ON CONFLICT DO NOTHING
                """);
        db.update("""
                INSERT INTO room_application(id,room_id,room_name,applicant,department,starts_at,ends_at,purpose,submitted_at,deadline,status)
                SELECT gen_random_uuid(),'ui-m2-cc32fb','协作研讨室','applicant','CS',now()+interval '1 hour',
                       now()+interval '2 hours',purpose,now(),now()+interval '1 hour','APPROVED'
                FROM (VALUES ('应用系统设计讨论 cc32fb'), ('实验批次 cc32fb')) AS old(purpose)
                """);
        demo.run(null);
        demo.run(null);
        assertEquals("联合研讨室管理员（教学楼B 4楼 419）", db.queryForObject(
                "SELECT display_name FROM access_role WHERE name='研讨室查验 cc32fb'", String.class));
        assertNull(db.queryForObject("SELECT display_name FROM access_role WHERE name='志愿者 cc32fb'", String.class));
        assertEquals(2, db.queryForObject("""
                SELECT count(*) FROM room_application WHERE room_id='ui-m2-cc32fb'
                AND purpose IN ('应用系统设计讨论','实验批次 cc32fb')
                """, Integer.class));
    }

    @Test
    void legacyRoomsGetAvailableDoorsWhileCustomRoomsAndHistoricalSnapshotsAreProtected() {
        db.update("INSERT INTO seat_building VALUES ('教学楼B'),('信息楼') ON CONFLICT DO NOTHING");
        db.update("""
                INSERT INTO seat_room(id,name,department,open_hour,close_hour,building,floor,room_number) VALUES
                    ('rep-abcd123456','rep-abcd123456','CS',8,22,NULL,NULL,NULL),
                    ('rep-dcba654321','多媒体教室','CS',8,22,NULL,NULL,NULL),
                    ('custom-old-building','数据实验室','CS',8,22,'信息楼',1,'101'),
                    ('reserved-door','实验准备室','CS',8,22,'教学楼B',4,'401')
                """);
        db.update("INSERT INTO seat_catalog(id,room_id,label,outlet) VALUES ('rep-abcd123456-A','rep-abcd123456','A','FIXED')");
        db.update("""
                INSERT INTO room_application(id,room_id,room_name,applicant,department,starts_at,ends_at,purpose,submitted_at,deadline,status)
                SELECT gen_random_uuid(),'rep-abcd123456',name,'admin','CS',now()+interval '1 hour',
                       now()+interval '2 hours','课程准备',now(),now()+interval '1 hour','APPROVED'
                FROM (VALUES ('rep-abcd123456'),('原会议室')) AS old(name)
                """);
        demo.run(null);
        assertEquals("综合实验室/教学楼B/402", db.queryForObject("""
                SELECT name||'/'||building||'/'||room_number FROM seat_room WHERE id='rep-abcd123456'
                """, String.class));
        assertEquals("A01", db.queryForObject("SELECT label FROM seat_catalog WHERE id='rep-abcd123456-A'", String.class));
        assertEquals(1, db.queryForObject("""
                SELECT count(*) FROM room_application WHERE room_id='rep-abcd123456' AND room_name='综合实验室'
                  AND building='教学楼B' AND floor=4 AND room_number='402' AND status='APPROVED'
                """, Integer.class));
        assertEquals(1, db.queryForObject("""
                SELECT count(*) FROM room_application WHERE room_id='rep-abcd123456' AND room_name='原会议室' AND building IS NULL
                """, Integer.class));
        assertNull(db.queryForObject("SELECT building FROM seat_room WHERE id='rep-dcba654321'", String.class));
        assertEquals("信息楼", db.queryForObject("SELECT building FROM seat_room WHERE id='custom-old-building'", String.class));
        db.update("UPDATE seat_room SET name='机器人实验室' WHERE id='rep-abcd123456'");
        demo.run(null);
        assertEquals("机器人实验室", db.queryForObject("SELECT name FROM seat_room WHERE id='rep-abcd123456'", String.class));
        assertEquals(1, db.queryForObject("""
                SELECT count(*) FROM room_application WHERE room_id='rep-abcd123456' AND room_name='综合实验室' AND room_number='402'
                """, Integer.class));
    }
}
