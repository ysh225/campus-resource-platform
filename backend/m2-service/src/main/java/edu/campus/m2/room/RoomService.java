package edu.campus.m2.room;

import edu.campus.m2.security.CurrentUser;
import edu.campus.m2.security.M2Authorization;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
@Transactional(readOnly = true)
public class RoomService {
    public record CheckRequest(OffsetDateTime startTime, OffsetDateTime endTime, Integer attendeeCount) {}
    public record Violation(String code, String message) {}
    public record CheckResult(String roomId, OffsetDateTime startTime, OffsetDateTime endTime, int attendeeCount,
                              boolean eligible, List<Violation> violations, String checkScope,
                              List<String> notChecked, Instant evaluatedAt) {}
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private final RoomCatalog catalog;
    private final M2Authorization authorization;
    private final RoomApplicationRules rules;
    private final Clock clock;

    public RoomService(RoomCatalog catalog, M2Authorization authorization, RoomApplicationRules rules, Clock clock) {
        this.catalog = catalog; this.authorization = authorization; this.rules = rules; this.clock = clock;
    }

    public RoomCatalog.Page<RoomCatalog.Room> search(int page, int size, String building, Integer minCapacity, boolean disabled) {
        if (page < 1 || size < 1 || size > 100 || (minCapacity != null && (minCapacity < 1 || minCapacity > 10000))) {
            throw RoomProblem.invalid("分页或容量参数超出允许范围");
        }
        if (building != null && (building.isBlank() || building.length() > 64)) throw RoomProblem.invalid("楼栋编码格式不正确");
        return catalog.search(visibleDepartments(authorization.currentUser()),
                new RoomCatalog.Search(page, size, building, minCapacity, disabled));
    }

    public RoomCatalog.Detail detail(String roomId) {
        RoomCatalog.Room room = visibleRoom(roomId, authorization.currentUser());
        return new RoomCatalog.Detail(room, catalog.openingWindows(roomId));
    }

    public CheckResult check(String roomId, CheckRequest request) {
        RoomCatalog.Room room = requireApplicationRoom(roomId);
        return checkRoom(room, request);
    }

    public RoomCatalog.Room requireApplicationRoom(String roomId) {
        CurrentUser user = authorization.requireApplicant();
        RoomCatalog.Room room = visibleRoom(roomId, user);
        if ("DEPARTMENT".equals(room.accessScope()) && !user.departmentId().equals(room.departmentId())) {
            throw edu.campus.m2.security.AccessProblem.forbidden();
        }
        return room;
    }

    private CheckResult checkRoom(RoomCatalog.Room room, CheckRequest request) {
        String roomId = room.id();
        if (request == null || request.startTime() == null || request.endTime() == null || request.attendeeCount() == null
                || request.attendeeCount() < 1 || request.attendeeCount() > 10000
                || request.startTime().getYear() < 1 || request.startTime().getYear() > 9999
                || request.endTime().getYear() < 1 || request.endTime().getYear() > 9999
                || !request.endTime().isAfter(request.startTime())) {
            throw RoomProblem.invalid("必须提供带时区的有效起止时间和1～10000的整数人数，结束时间须晚于开始时间");
        }
        ZonedDateTime start = request.startTime().atZoneSameInstant(ZONE);
        ZonedDateTime end = request.endTime().atZoneSameInstant(ZONE);
        Instant now = clock.instant();
        var options = rules.options();
        List<Violation> violations = new ArrayList<>();
        if (!room.enabled()) violations.add(new Violation("ROOM_DISABLED", "教室已停用"));
        if (request.attendeeCount() > room.capacity()) violations.add(new Violation("CAPACITY_EXCEEDED", "人数超过教室容量"));
        if (!start.toInstant().isAfter(now)) violations.add(new Violation("START_IN_PAST", "开始时间必须晚于当前时间"));
        else if (start.toInstant().isBefore(now.plus(Duration.ofMinutes(options.minLeadMinutes())))) {
            violations.add(new Violation("INSUFFICIENT_LEAD_TIME", "不满足最短提前申请时间"));
        }
        if (start.toLocalDate().isAfter(now.atZone(ZONE).toLocalDate().plusDays(options.maxAdvanceDays()))) {
            violations.add(new Violation("ADVANCE_WINDOW_EXCEEDED", "超过可提前申请的日期范围"));
        }
        if (Duration.between(start, end).compareTo(Duration.ofMinutes(options.maxDurationMinutes())) > 0) {
            violations.add(new Violation("DURATION_EXCEEDED", "超过单次申请最长时长"));
        }
        if (!aligned(start, options.timeStepMinutes()) || !aligned(end, options.timeStepMinutes())) {
            violations.add(new Violation("TIME_STEP_MISMATCH", "起止时间不符合时间粒度"));
        }
        // [start,end): ending exactly at the next midnight still belongs to the starting day's window.
        boolean oneDay = start.toLocalDate().equals(end.minusNanos(1).toLocalDate());
        if (!oneDay) violations.add(new Violation("CROSS_DAY_NOT_SUPPORTED", "当前不支持跨开放日申请"));
        else if (!covered(catalog.openingWindows(roomId), start, end)) {
            violations.add(new Violation("OUTSIDE_OPENING_HOURS", "时段未完整落在教室开放时间内"));
        }
        return new CheckResult(roomId, start.toOffsetDateTime(), end.toOffsetDateTime(), request.attendeeCount(),
                violations.isEmpty(), List.copyOf(violations), options.checkScope(),
                List.of("M2_RESERVATION_CONFLICTS", "M1_SEAT_RESERVATIONS", "M3_REPAIRS"), now);
    }

    /** Later submission/approval services must re-evaluate, never trust a prior client-side check. */
    public CheckResult requireEligible(String roomId, CheckRequest request) {
        CheckResult result = check(roomId, request);
        if (!result.eligible()) {
            Violation first = result.violations().getFirst();
            throw new RoomProblem(409, first.code(), first.message());
        }
        return result;
    }

    private Set<String> visibleDepartments(CurrentUser user) {
        Set<String> departments = new HashSet<>();
        departments.add(user.departmentId());
        if (authorization.canReview(user)) departments.addAll(user.approvalDepartmentIds());
        return departments;
    }

    private RoomCatalog.Room visibleRoom(String id, CurrentUser user) {
        if (id == null || id.isBlank() || id.length() > 64) throw RoomProblem.notFound();
        RoomCatalog.Room room = catalog.findById(id).orElseThrow(RoomProblem::notFound);
        if (!"CAMPUS".equals(room.accessScope()) && !visibleDepartments(user).contains(room.departmentId())) {
            throw RoomProblem.notFound();
        }
        return room;
    }

    private static boolean aligned(ZonedDateTime time, int step) {
        return time.getMinute() % step == 0 && time.getSecond() == 0 && time.getNano() == 0;
    }

    private static boolean covered(List<RoomCatalog.OpeningWindow> windows, ZonedDateTime start, ZonedDateTime end) {
        long cursor = start.toLocalTime().toNanoOfDay();
        long target = end.toLocalDate().isAfter(start.toLocalDate()) ? Duration.ofDays(1).toNanos() : end.toLocalTime().toNanoOfDay();
        for (var window : windows) {
            if (window.dayOfWeek() != start.getDayOfWeek().getValue()) continue;
            long opening = Duration.ofMinutes(window.startMinute()).toNanos();
            long closing = Duration.ofMinutes(window.endMinute()).toNanos();
            if (closing <= cursor) continue;
            if (opening > cursor) return false;
            cursor = Math.max(cursor, closing);
            if (cursor >= target) return true;
        }
        return false;
    }
}
