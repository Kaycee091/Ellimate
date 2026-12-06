// TEST HARNESS ONLY (never built into the real dashboard): replaces
// src/api.ts with made-up data so the real screens can be rendered and
// screenshotted without an admin account. Names are fictional.
import type { ActivityEvent, ApartmentDetail, ApartmentRow, AuditRow, GrowthDay, Me, Overview, Paged, UserDetail, UserRow } from "../../src/api";
export type * from "../../src/api";
import type { MemberFilters } from "../../src/lib/format";

export const configured = true;
const me: Me = { is_platform_admin: true, user_id: "00000000-0000-4000-8000-000000000001", email: "admin@example.test", name: "Test Admin" };
const day = (n: number) => new Date(Date.now() - n * 86_400_000).toISOString();
const apts = [
  { id: "10000000-0000-4000-8000-000000000001", name: "Maple Court Flat 4" },
  { id: "10000000-0000-4000-8000-000000000002", name: "Harbour View 12B" },
];
const users: UserRow[] = Array.from({ length: 9 }, (_, i) => ({
  id: `20000000-0000-4000-8000-00000000000${i}`,
  email: `person${i}@example.test`,
  name: ["Ada Obi", "Ben Carter", "Chioma Eze", "Dan Lee", "Efe Musa", "Fola Ade", "Gina Park", "Hassan Ali", "Ivy Chen"][i],
  avatar_url: null,
  created_at: day(i * 9 + 1),
  last_sign_in_at: i % 3 === 0 ? null : day(i),
  status: i === 4 ? "suspended" : "active",
  is_super_admin: i === 0,
  memberships: i < 3 ? [{ apartment_id: apts[0].id, apartment_name: apts[0].name, role: i === 0 ? "main_admin" : i === 1 ? "admin" : "member", joined_at: day(30) }]
    : i < 6 ? [{ apartment_id: apts[1].id, apartment_name: apts[1].name, role: i === 3 ? "main_admin" : "member", joined_at: day(20) }] : [],
}));
const growth: GrowthDay[] = Array.from({ length: 90 }, (_, i) => ({
  day: day(89 - i).slice(0, 10), new_users: i % 11 === 0 ? 1 : 0, new_apartments: i % 40 === 0 ? 1 : 0,
  users_total: 3 + Math.floor(i / 11), apartments_total: 1 + Math.floor(i / 40),
}));
const activity: ActivityEvent[] = [
  { at: day(0.01), type: "user_registered", user_id: users[8].id, user_name: users[8].name },
  { at: day(0.2), type: "member_joined", user_id: users[2].id, user_name: users[2].name, apartment_id: apts[0].id, apartment_name: apts[0].name },
  { at: day(1), type: "account_suspended", user_id: users[4].id, user_name: users[4].name, actor: "admin@example.test" },
  { at: day(3), type: "apartment_created", user_id: users[3].id, user_name: users[3].name, apartment_id: apts[1].id, apartment_name: apts[1].name },
];
const ok = <T,>(v: T) => new Promise<T>((r) => setTimeout(() => r(v), 30));

export const supabase = {
  auth: {
    getSession: async () => ({ data: { session: { user: { id: me.user_id } } } }),
    signInWithPassword: async () => ({ error: null }),
    signOut: async () => ({ error: null }),
    onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
  },
  removeChannel: async () => "ok",
};
export const currentSession = async () => ({ user: { id: me.user_id } });
export const subscribePlatformChanges = () => ({}) as never;

const support = [
  { id: "s1", created_at: day(0), updated_at: day(0), category: "problem", subject: "Laundry booking does not save",
    message: "When I pick 18:00 and tap Book, the slot stays empty.\nPhone: Android 14.", status: "open" as const,
    admin_note: null, app_version: "1.0.0+6", closed_at: null, user_id: users[2].id, user_email: users[2].email,
    user_name: users[2].name, apartment_id: apts[0].id, apartment_name: apts[0].name },
  { id: "s2", created_at: day(1), updated_at: day(1), category: "account", subject: "Cannot join with my invitation code",
    message: "It says the code is no longer valid.", status: "open" as const, admin_note: null, app_version: "1.0.0+6",
    closed_at: null, user_id: users[6].id, user_email: users[6].email, user_name: users[6].name,
    apartment_id: null, apartment_name: null },
  { id: "s3", created_at: day(3), updated_at: day(2), category: "feedback", subject: "Dark mode please",
    message: "Would love a dark theme for night use.", status: "in_progress" as const, admin_note: "Planned for a later release.",
    app_version: "1.0.0+5", closed_at: null, user_id: users[1].id, user_email: users[1].email, user_name: users[1].name,
    apartment_id: apts[0].id, apartment_name: apts[0].name },
];

export const api = {
  whoami: () => ok(me),
  overview: () => ok<Overview>({ users_total: 9, users_new_today: 1, users_new_7d: 2, users_new_30d: 4, users_without_apartment: 3,
    users_suspended: 1, apartments_total: 2, apartments_new_30d: 1, memberships_total: 6, super_admins: 1, generated_at: day(0) }),
  growth: () => ok(growth),
  listUsers: (f: MemberFilters, limit: number, offset: number) => {
    const rows = users.filter((u) => (!f.status || u.status === f.status) && (!f.withoutApartment || u.memberships.length === 0)
      && (!f.search || (u.name + " " + u.email).toLowerCase().includes(f.search.toLowerCase())));
    return ok<Paged<UserRow>>({ total: rows.length, limit, offset, rows: rows.slice(offset, offset + limit) });
  },
  getUser: (id: string) => {
    const u = users.find((x) => x.id === id) ?? users[4];
    return ok<UserDetail>({ ...u, email_confirmed_at: u.created_at, sign_in_methods: ["email"], status_reason: u.status === "suspended" ? "Repeated spam in apartment chat" : null,
      status_changed_at: u.status === "suspended" ? day(1) : null, devices_registered: 1,
      membership_history: u.memberships.map((m) => ({ at: m.joined_at, action: "member_joined", apartment_id: m.apartment_id, apartment_name: m.apartment_name })),
      audit: u.status === "suspended" ? [{ at: day(1), action: "account_suspended", actor: "admin@example.test", details: { reason: "Repeated spam in apartment chat" } }] : [] });
  },
  listApartments: (_s: string, limit: number, offset: number) => ok<Paged<ApartmentRow>>({ total: 2, limit, offset, rows: apts.map((a, i) => ({
    ...a, created_at: day(60 - i * 30), member_count: 3, status: "active",
    main_admin: { id: users[i * 3].id, name: users[i * 3].name, email: users[i * 3].email } })) }),
  getApartment: (id: string) => ok<ApartmentDetail>({ id, name: apts[0].name, created_at: day(60), invite_active: true, main_admin_id: users[0].id,
    members: users.slice(0, 3).map((u) => ({ user_id: u.id, name: u.name, email: u.email, avatar_url: null, role: u.memberships[0].role, joined_at: u.memberships[0].joined_at, status: u.status })),
    membership_history: [{ at: day(0.2), action: "member_joined", user_id: users[2].id, user_name: users[2].name }] }),
  activity: () => ok(activity),
  auditLog: () => ok<{ total: number; rows: AuditRow[] }>({ total: 1, rows: [{ id: 1, at: day(1), action: "account_suspended", actor: "admin@example.test",
    target_user_id: users[4].id, target_name: users[4].name, details: { reason: "Repeated spam in apartment chat" } }] }),
  listSupport: (status: string, _q: string, limit: number, offset: number) => {
    const all = support.filter((r) => !status || r.status === status);
    return ok({ total: all.length, limit, offset, open: 2, in_progress: 1, rows: all.slice(offset, offset + limit) });
  },
  updateSupport: async (id: string, status: "open" | "in_progress" | "closed") => ({ id, status, changed: true }),
  setStatus: async () => ({ user_id: "", status: "active" as const, changed: true }),
};
