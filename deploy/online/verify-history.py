"""Check the persisted records created by the three test-stack smoke flows."""
from smoke import BrowserSession


student = BrowserSession()
student.login("student1")
for endpoint, status in (
    ("/api/reservations", "CHECKED_IN"),
    ("/api/room-applications", "APPROVED"),
    ("/api/repairs", "CLOSED"),
):
    records = student.call(endpoint)
    if not any(record["status"] == status for record in records):
        raise SystemExit(f"Expected {status} in {endpoint} after switching versions")
print("PASS retained check-in, approved application and closed repair")
