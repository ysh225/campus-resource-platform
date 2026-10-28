package edu.campus.m2.application;

public class ApplicationProblem extends RuntimeException {
    private final int status;
    private final String code;
    public ApplicationProblem(int status, String code, String message) {
        super(message); this.status = status; this.code = code;
    }
    public int status() { return status; }
    public String code() { return code; }
    public static ApplicationProblem invalid(String message) { return new ApplicationProblem(400, "INVALID_ARGUMENT", message); }
    public static ApplicationProblem conflict(String code, String message) { return new ApplicationProblem(409, code, message); }
}
