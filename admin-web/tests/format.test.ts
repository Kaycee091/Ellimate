import { test } from "node:test";
import assert from "node:assert/strict";
import {
  activityKind,
  activityText,
  dayStart,
  EMPTY_FILTERS,
  errorMessage,
  filtersFromQuery,
  filtersToQuery,
  initials,
  isAccessLost,
  memberQuery,
  pageInfo,
  relativeTime,
  roleLabel,
  safeImageUrl,
} from "../src/lib/format.ts";
import { areaPath, linePath, nearestIndex, niceTicks, project } from "../src/lib/chart.ts";
import { parseRoute } from "../src/lib/router.ts";

test("role labels match the app's wording", () => {
  assert.equal(roleLabel("main_admin"), "Main Admin");
  assert.equal(roleLabel("admin"), "Administrator");
  assert.equal(roleLabel("member"), "Regular Member");
  assert.equal(roleLabel("weird"), "Member");
});

test("member filters → admin_list_users parameters", () => {
  const q = memberQuery({ ...EMPTY_FILTERS, search: "  ada ", status: "suspended", withoutApartment: true }, 25, 50);
  assert.equal(q.p_search, "ada");
  assert.equal(q.p_status, "suspended");
  assert.equal(q.p_apartment_id, null);
  assert.equal(q.p_without_apartment, true);
  assert.equal(q.p_limit, 25);
  assert.equal(q.p_offset, 50);
  assert.equal(memberQuery(EMPTY_FILTERS, 25, 0).p_search, null);
});

test("registered 'until' includes the whole day", () => {
  const q = memberQuery({ ...EMPTY_FILTERS, registeredFrom: "2026-12-01", registeredTo: "2026-12-05" }, 25, 0);
  const from = new Date(q.p_registered_from!);
  const to = new Date(q.p_registered_to!);
  assert.equal(from.getDate(), 1);
  assert.equal((to.getTime() - new Date(dayStart("2026-12-05")!).getTime()) / 3_600_000, 24);
  assert.equal(dayStart("05/12/2026"), null);
});

test("filters survive the URL round trip and reject junk", () => {
  const f = { ...EMPTY_FILTERS, search: "kay", status: "active" as const, registeredFrom: "2026-01-02", withoutApartment: true };
  assert.deepEqual(filtersFromQuery(filtersToQuery(f)), f);
  const junk = filtersFromQuery("status=root&apartment=1%20OR%201=1&from=yesterday&q=" + "x".repeat(500));
  assert.equal(junk.status, "");
  assert.equal(junk.apartmentId, "");
  assert.equal(junk.registeredFrom, "");
  assert.equal(junk.search.length, 100);
});

test("pagination numbers", () => {
  assert.deepEqual(pageInfo(0, 25, 0), { from: 0, to: 0, total: 0, page: 1, pages: 1, hasPrev: false, hasNext: false });
  const p = pageInfo(60, 25, 25);
  assert.equal(p.from, 26);
  assert.equal(p.to, 50);
  assert.equal(p.page, 2);
  assert.equal(p.pages, 3);
  assert.ok(p.hasPrev && p.hasNext);
  assert.equal(pageInfo(60, 25, 50).hasNext, false);
});

test("only http(s) avatar URLs are used", () => {
  assert.equal(safeImageUrl("javascript:alert(1)"), null);
  assert.equal(safeImageUrl("data:image/svg+xml,<svg onload=alert(1)>"), null);
  assert.equal(safeImageUrl("not a url"), null);
  assert.equal(safeImageUrl("https://x.supabase.co/a.png"), "https://x.supabase.co/a.png");
});

test("activity sentences and kinds", () => {
  assert.equal(activityText({ type: "user_registered", user_name: "Ada" }), "Ada registered");
  assert.equal(activityText({ type: "member_joined", user_name: "Ada", apartment_name: "Flat 3" }), "Ada joined Flat 3");
  assert.equal(activityText({ type: "account_suspended", user_name: null }), "Unnamed account's account was suspended");
  assert.equal(activityKind("apartment_created"), "apartment");
  assert.equal(activityKind("member_left"), "membership");
  assert.equal(activityKind("account_reactivated"), "admin");
});

test("server errors become plain messages; access loss is detected", () => {
  assert.match(errorMessage({ message: "forbidden" }), /not allowed/);
  assert.match(errorMessage({ message: "reason_required" }), /reason/);
  assert.match(errorMessage({ message: "Invalid login credentials" }), /Wrong email or password/);
  assert.match(errorMessage({ message: "User is banned" }), /suspended/);
  assert.match(errorMessage({ message: "TypeError: Failed to fetch" }), /internet/);
  assert.match(errorMessage({ message: "duplicate key value" }), /Something went wrong/);
  assert.ok(isAccessLost({ message: "forbidden" }));
  assert.ok(isAccessLost({ message: "account_suspended" }));
  assert.ok(!isAccessLost({ message: "user_not_found" }));
});

test("relative times and initials", () => {
  const now = new Date("2026-12-06T12:00:00Z");
  assert.equal(relativeTime("2026-12-06T11:59:30Z", now), "just now");
  assert.equal(relativeTime("2026-12-06T11:00:00Z", now), "1 h ago");
  assert.equal(relativeTime("2026-12-04T12:00:00Z", now), "2 days ago");
  assert.equal(relativeTime(null, now), "Never");
  assert.equal(initials("Ada Lovelace"), "AL");
  assert.equal(initials("", "kay@example.com"), "KA");
});

test("chart geometry", () => {
  assert.deepEqual(niceTicks(10), [0, 5, 10]);
  assert.deepEqual(niceTicks(15), [0, 5, 10, 15]);
  assert.deepEqual(niceTicks(3), [0, 1, 2, 3]);
  assert.deepEqual(niceTicks(0), [0, 1]);
  const t = niceTicks(1234);
  assert.ok(t[t.length - 1] >= 1234 && t[0] === 0);
  const plot = { width: 100, height: 60, left: 0, right: 0, top: 0, bottom: 0 };
  const pts = project([0, 5, 10], 10, plot);
  assert.deepEqual(pts, [{ x: 0, y: 60 }, { x: 50, y: 30 }, { x: 100, y: 0 }]);
  assert.equal(linePath(pts), "M0.0,60.0 L50.0,30.0 L100.0,0.0");
  assert.ok(areaPath(pts, 60).endsWith("Z"));
  assert.equal(nearestIndex(pts, 60), 1);
  assert.deepEqual(project([7], 10, plot), [{ x: 50, y: 18 }]);
});

test("routes", () => {
  const id = "0b2f6a4e-1c2d-4e5f-8a9b-0c1d2e3f4a5b";
  assert.equal(parseRoute("").name, "overview");
  assert.equal(parseRoute("#/").name, "overview");
  assert.deepEqual(parseRoute(`#/members/${id}`), { name: "member", id, query: "", section: "members" });
  assert.equal(parseRoute("#/members?q=ada&status=active").query, "q=ada&status=active");
  assert.equal(parseRoute("#/members/../../etc").name, "notfound");
  assert.equal(parseRoute("#/apartments/not-a-uuid").name, "notfound");
  assert.equal(parseRoute(`#/apartments/${id}`).section, "apartments");
  assert.equal(parseRoute("#/audit").name, "audit");
  assert.equal(parseRoute("#/admin").name, "notfound");
});

test("support labels and status filter from the URL", async () => {
  const f = await import("../src/lib/format.ts");
  assert.equal(f.supportStatusLabel("in_progress"), "In progress");
  assert.equal(f.supportStatusLabel("closed"), "Closed");
  assert.equal(f.supportStatusLabel("open"), "Open");
  assert.equal(f.supportCategoryLabel("problem"), "Something is not working");
  assert.equal(f.supportCategoryLabel("<script>"), "Other");
  assert.equal(f.supportStatusFromQuery("status=closed"), "closed");
  assert.equal(f.supportStatusFromQuery("status=all"), "");
  assert.equal(f.supportStatusFromQuery("status=drop%20table"), "");
  assert.equal(f.activityText({ type: "support_request_updated", user_name: "Ada" }), "Support request from Ada updated");
  assert.match(f.errorMessage({ message: "request_not_found" }), /no longer exists/);
  assert.equal(parseRoute("#/support?status=closed").query, "status=closed");
});
