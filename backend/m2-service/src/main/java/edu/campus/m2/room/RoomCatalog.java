package edu.campus.m2.room;

import java.util.List;
import java.util.Optional;
import java.util.Set;

/** Static room boundary: replace the local implementation when D2 is integrated. */
public interface RoomCatalog {
    record Room(String id, String name, String buildingCode, String buildingName, String roomNumber,
                int capacity, String departmentId, String accessScope, boolean enabled) {}
    record OpeningWindow(int dayOfWeek, int startMinute, int endMinute) {}
    record Search(int page, int size, String buildingCode, Integer minCapacity, boolean includeDisabled) {}
    record Page<T>(List<T> items, long total, int page, int size) {}
    record Detail(Room room, List<OpeningWindow> openingWindows) {}

    Page<Room> search(Set<String> visibleDepartments, Search search);
    Optional<Room> findById(String roomId);
    List<OpeningWindow> openingWindows(String roomId);
}
