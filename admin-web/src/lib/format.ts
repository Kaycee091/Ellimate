// Pure helpers (no DOM, no network) so they can be unit-tested with
// `node --test` (tests/format.test.ts).

export type Role = "main_admin" | "admin" | "member";
export type AccountStatus = "active" | "suspended";

export const ROLE_LABELS: Record<Role, string> = {
  main_admin: "Main Admin",
  admin: "Administrator",
  member: "Regular Member",
};

export function roleLabel(role: string | null | undefined): string {
  return ROLE_LABELS[role as Role] ?? "Member";
}

export function statusLabel(status: string | null | undefined): string {
  return status === "suspended" ? "Suspended" : "Active";
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const pad = (n: number) => String(n).padStart(2, "0");

/** "5 Dec 2026" in the browser's time zone. */
export function formatDate(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "—";
  return `${d.getDate()} ${MONTHS[d.getMonth()]} ${d.getFullYear()}`;
}

/** "5 Dec 2026, 14:03". */
export function formatDateTime(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "—";
  return `${formatDate(iso)}, ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** "just now", "5 min ago", "3 h ago", "2 days ago", else the date. */
export function relativeTime(iso: string | null | undefined, now: Date = new Date()): string {
  if (!iso) return "Never";
  const t = new Date(iso).getTime();
  if (Number.isNaN(t)) return "—";
  const s = Math.round((now.getTime() - t) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  const days = Math.floor(s / 86400);
  if (days < 30) return days === 1 ? "1 day ago" : `${days} days ago`;
  return formatDate(iso);
}

export function initials(name: string | null | undefined, email?: string | null): string {
  const src = (name ?? "").trim() || (email ?? "").split("@")[0] || "?";
  const parts = src.split(/\s+/).filter(Boolean);
  const letters = parts.length > 1 ? parts[0][0] + parts[parts.length - 1][0] : src.slice(0, 2);
  return letters.toUpperCase();
}

export function displayName(name: string | null | undefined): string {
  const n = (name ?? "").trim();
  return n || "Unnamed account";
}

/** Only http(s) images are shown (never javascript:, data: from users, …). */
export function safeImageUrl(url: string | null | undefined): string | null {
  if (!url) return null;
  try {
    const u = new URL(url);
    return u.protocol === "https:" || u.protocol === "http:" ? u.toString() : null;
  } catch {
    return null;
  }
}

export interface PageInfo {
  from: number;
  to: number;
  total: number;
  page: number;
  pages: number;
  hasPrev: boolean;
  hasNext: boolean;
}

export function pageInfo(total: number, limit: number, offset: number): PageInfo {
  const pages = Math.max(1, Math.ceil(total / limit));
  const page = Math.min(pages, Math.floor(offset / limit) + 1);
  return {
    from: total === 0 ? 0 : offset + 1,
    to: Math.min(total, offset + limit),
    total,
    page,
    pages,
    hasPrev: offset > 0,
    hasNext: offset + limit < total,
  };
}

export interface MemberFilters {
  search: string;
  apartmentId: string;
  status: "" | AccountStatus;
  registeredFrom: string; // yyyy-mm-dd (local)
  registeredTo: string; // yyyy-mm-dd (local), inclusive
  withoutApartment: boolean;
}

export const EMPTY_FILTERS: MemberFilters = {
  search: "",
  apartmentId: "",
  status: "",
  registeredFrom: "",
  registeredTo: "",
  withoutApartment: false,
};

/** Local calendar day → ISO instant at its start. */
export function dayStart(ymd: string): string | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(ymd);
  if (!m) return null;
  const d = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return Number.isNaN(d.getTime()) ? null : d.toISOString();
}

/** The admin_list_users parameters for these filters and page. */
export function memberQuery(f: MemberFilters, limit: number, offset: number) {
  const to = dayStart(f.registeredTo);
  return {
    p_search: f.search.trim() || null,
    p_apartment_id: f.apartmentId || null,
    p_status: f.status || null,
    p_registered_from: dayStart(f.registeredFrom),
    // "to" is inclusive: up to the start of the next day.
    p_registered_to: to ? new Date(new Date(to).getTime() + 86_400_000).toISOString() : null,
    p_without_apartment: f.withoutApartment,
    p_limit: limit,
    p_offset: offset,
  };
}

/** Filters ↔ URL query (so a filtered list can be bookmarked / refreshed). */
export function filtersToQuery(f: MemberFilters): string {
  const q = new URLSearchParams();
  if (f.search.trim()) q.set("q", f.search.trim());
  if (f.apartmentId) q.set("apartment", f.apartmentId);
  if (f.status) q.set("status", f.status);
  if (f.registeredFrom) q.set("from", f.registeredFrom);
  if (f.registeredTo) q.set("to", f.registeredTo);
  if (f.withoutApartment) q.set("noapt", "1");
  return q.toString();
}

export function filtersFromQuery(query: string): MemberFilters {
  const q = new URLSearchParams(query);
  const status = q.get("status");
  const ymd = (v: string | null) => (v && /^\d{4}-\d{2}-\d{2}$/.test(v) ? v : "");
  const uuid = (v: string | null) => (v && /^[0-9a-f-]{36}$/i.test(v) ? v : "");
  return {
    search: (q.get("q") ?? "").slice(0, 100),
    apartmentId: uuid(q.get("apartment")),
    status: status === "active" || status === "suspended" ? status : "",
    registeredFrom: ymd(q.get("from")),
    registeredTo: ymd(q.get("to")),
    withoutApartment: q.get("noapt") === "1",
  };
}

/** A readable sentence for a platform activity event. */
export function activityText(e: {
  type: string;
  user_name?: string | null;
  apartment_name?: string | null;
  actor?: string | null;
}): string {
  const who = displayName(e.user_name);
  const apt = e.apartment_name?.trim() || "an apartment";
  switch (e.type) {
    case "user_registered":
      return `${who} registered`;
    case "apartment_created":
      return `${who} created ${apt}`;
    case "member_joined":
      return `${who} joined ${apt}`;
    case "member_left":
      return `${who} left ${apt}`;
    case "member_removed":
      return `${who} was removed from ${apt}`;
    case "admin_promoted":
      return `${who} became an administrator of ${apt}`;
    case "admin_demoted":
      return `${who} is no longer an administrator of ${apt}`;
    case "ownership_transferred":
      return `${who} became Main Admin of ${apt}`;
    case "account_suspended":
      return `${who}'s account was suspended`;
    case "account_reactivated":
      return `${who}'s account was reactivated`;
    case "super_admin_granted":
      return `${who} became a Super Admin`;
    case "super_admin_revoked":
      return `${who} is no longer a Super Admin`;
    case "support_request_updated":
      return `Support request from ${who} updated`;
    default:
      return `${who}: ${e.type.replace(/_/g, " ")}`;
  }
}

export function activityKind(type: string): "user" | "apartment" | "membership" | "admin" {
  if (type === "user_registered") return "user";
  if (type === "apartment_created") return "apartment";
  if (type.startsWith("member_") || type.startsWith("admin_") || type === "ownership_transferred") {
    return "membership";
  }
  return "admin";
}

/** A user-facing message for an error from Supabase. */
export function errorMessage(err: unknown): string {
  const raw =
    typeof err === "string"
      ? err
      : (err as { message?: string; code?: string } | null)?.message ?? "";
  const m = raw.toLowerCase();
  if (m.includes("forbidden")) return "Your account is not allowed to use the admin dashboard.";
  if (m.includes("account_suspended")) return "This account has been suspended.";
  if (m.includes("reason_required")) return "Please give a reason (at least 3 characters).";
  if (m.includes("cannot_change_own_account")) return "You cannot change your own account here.";
  if (m.includes("cannot_suspend_super_admin")) {
    return "A Super Admin cannot be suspended. Remove their Super Admin role first (SQL editor).";
  }
  if (m.includes("user_not_found")) return "This account no longer exists.";
  if (m.includes("apartment_not_found")) return "This apartment no longer exists.";
  if (m.includes("request_not_found")) return "This support request no longer exists.";
  if (m.includes("invalid login credentials")) return "Wrong email or password.";
  if (m.includes("email not confirmed")) return "Confirm your email address first (check your inbox).";
  if (m.includes("banned")) return "This account has been suspended.";
  if (m.includes("failed to fetch") || m.includes("network")) {
    return "Cannot reach the server. Check your internet connection.";
  }
  if (m.includes("jwt") || m.includes("session")) return "Your session has ended. Please sign in again.";
  return "Something went wrong. Please try again.";
}

/** Errors that mean the session can no longer use the dashboard. */
export function isAccessLost(err: unknown): boolean {
  const m = ((err as { message?: string } | null)?.message ?? String(err ?? "")).toLowerCase();
  return m.includes("forbidden") || m.includes("account_suspended") || m.includes("jwt expired");
}

export function formatCount(n: number | string | null | undefined): string {
  const v = Number(n ?? 0);
  return Number.isFinite(v) ? v.toLocaleString("en-US") : "—";
}

export type SupportStatus = "open" | "in_progress" | "closed";
export const SUPPORT_STATUSES: SupportStatus[] = ["open", "in_progress", "closed"];

export function supportStatusLabel(s: string | null | undefined): string {
  return s === "in_progress" ? "In progress" : s === "closed" ? "Closed" : "Open";
}

export function supportCategoryLabel(c: string | null | undefined): string {
  switch (c) {
    case "problem": return "Something is not working";
    case "account": return "Account or sign-in";
    case "apartment": return "Apartment or roommates";
    case "feedback": return "Idea or feedback";
    default: return "Other";
  }
}

/** Status filter from the URL; anything unknown means "all". */
export function supportStatusFromQuery(query: string): SupportStatus | "" {
  const v = new URLSearchParams(query).get("status") ?? "";
  return (SUPPORT_STATUSES as string[]).includes(v) ? (v as SupportStatus) : "";
}
