package edu.campus.m2.room;

public class RoomProblem extends RuntimeException {
    private final int status;
    private final String code;
    public RoomProblem(int status, String code, String message) {
        super(message); this.status = status; this.code = code;
    }
    public int status() { return status; }
    public String code() { return code; }
    public static RoomProblem invalid(String message) { return new RoomProblem(400, "INVALID_ARGUMENT", message); }
    public static RoomProblem notFound() { return new RoomProblem(404, "ROOM_NOT_FOUND", "教室不存在或不可访问"); }
}
