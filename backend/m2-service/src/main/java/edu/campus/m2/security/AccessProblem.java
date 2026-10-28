package edu.campus.m2.security;

public class AccessProblem extends RuntimeException {
    private final int status;
    private final String code;

    private AccessProblem(int status, String code, String message) {
        super(message);
        this.status = status;
        this.code = code;
    }

    public int status() { return status; }
    public String code() { return code; }
    public static AccessProblem unauthorized() {
        return new AccessProblem(401, "UNAUTHORIZED", "请登录或检查凭据");
    }
    public static AccessProblem forbidden() {
        return new AccessProblem(403, "FORBIDDEN", "没有执行此操作的权限");
    }
    public static AccessProblem invalidRequest() {
        return new AccessProblem(400, "INVALID_ARGUMENT", "用户名或密码格式不正确");
    }
}
