package edu.campus.contract;

import java.util.List;

/** Seat-owned room catalogue, including retired rooms for historical records. */
public interface RoomDirectory {
    record RoomInfo(String id, String name, String department, int openHour, int closeHour,
                    List<Integer> weekdays, boolean enabled, String building, Integer floor, String roomNumber) {}

    List<RoomInfo> catalog();
    RoomInfo room(String id);
}
