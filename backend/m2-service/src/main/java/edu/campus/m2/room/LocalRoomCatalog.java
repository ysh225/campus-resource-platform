package edu.campus.m2.room;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Repository;

@Repository
public class LocalRoomCatalog implements RoomCatalog {
    private final JdbcTemplate jdbc;
    private final RowMapper<Room> mapper = (rs, row) -> new Room(rs.getString("id"), rs.getString("name"),
            rs.getString("building_code"), rs.getString("building_name"), rs.getString("room_number"),
            rs.getInt("capacity"), rs.getString("department_id"), rs.getString("access_scope"), rs.getBoolean("enabled"));
    public LocalRoomCatalog(JdbcTemplate jdbc) { this.jdbc = jdbc; }

    @Override
    public Page<Room> search(Set<String> departments, Search search) {
        List<Object> parameters = new ArrayList<>();
        String where = " WHERE (access_scope = 'CAMPUS'";
        if (!departments.isEmpty()) {
            where += " OR department_id IN (" + String.join(",", Collections.nCopies(departments.size(), "?")) + ")";
            parameters.addAll(departments);
        }
        where += ")";
        if (!search.includeDisabled()) where += " AND enabled = TRUE";
        if (search.buildingCode() != null) { where += " AND building_code = ?"; parameters.add(search.buildingCode()); }
        if (search.minCapacity() != null) { where += " AND capacity >= ?"; parameters.add(search.minCapacity()); }
        Long total = jdbc.queryForObject("SELECT COUNT(*) FROM m2_room" + where, Long.class, parameters.toArray());
        parameters.add(search.size());
        parameters.add((long) (search.page() - 1) * search.size());
        List<Room> items = jdbc.query("SELECT * FROM m2_room" + where + " ORDER BY building_code, room_number, id LIMIT ? OFFSET ?",
                mapper, parameters.toArray());
        return new Page<>(items, total == null ? 0 : total, search.page(), search.size());
    }

    @Override public Optional<Room> findById(String id) {
        return jdbc.query("SELECT * FROM m2_room WHERE id = ?", mapper, id).stream().findFirst();
    }
    @Override public List<OpeningWindow> openingWindows(String id) {
        return jdbc.query("SELECT day_of_week, start_minute, end_minute FROM m2_room_opening_window "
                        + "WHERE room_id = ? ORDER BY day_of_week, start_minute",
                (rs, row) -> new OpeningWindow(rs.getInt(1), rs.getInt(2), rs.getInt(3)), id);
    }
}
