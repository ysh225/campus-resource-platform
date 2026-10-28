package edu.campus.m2.room;

import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Profile;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

/** Development fixtures only. Existing room definitions and opening windows are preserved. */
@org.springframework.core.annotation.Order(20)
@Component
@Profile("dev")
@ConditionalOnProperty(name = "campus.m2.rooms.seed-enabled", havingValue = "true")
public class LocalRoomSeeder implements ApplicationRunner {
    private final JdbcTemplate jdbc;
    public LocalRoomSeeder(JdbcTemplate jdbc) { this.jdbc = jdbc; }
    @Override @Transactional
    public void run(ApplicationArguments args) {
        seed("m2-room-campus-101", "公共教室101", "教学楼A", "101", 40, "CAMPUS", true, 7, 480, 1320);
        seed("m2-room-software-201", "软件学院研讨室201", "教学楼A", "201", 24, "DEPARTMENT", true, 5, 540, 1080);
        seed("m2-room-disabled-301", "停用教室301", "教学楼A", "301", 80, "CAMPUS", false, 7, 480, 1320);
    }
    private void seed(String id, String name, String building, String number, int capacity, String scope,
                      boolean enabled, int days, int start, int end) {
        Integer count = jdbc.queryForObject("SELECT COUNT(*) FROM m2_room WHERE id = ?", Integer.class, id);
        if (count != null && count > 0) return;
        jdbc.update("INSERT INTO m2_room (id, name, building_code, building_name, room_number, capacity, department_id, access_scope, enabled) "
                        + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", id, name, "M2-BUILDING-A", building, number,
                capacity, "dept-software", scope, enabled);
        for (int day = 1; day <= days; day++) {
            jdbc.update("INSERT INTO m2_room_opening_window VALUES (?, ?, ?, ?)", id, day, start, end);
        }
    }
}
