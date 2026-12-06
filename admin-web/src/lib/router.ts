// Hash routes (#/members/<id>?…): work on any static host without rewrites.

export type RouteName =
  | "overview"
  | "members"
  | "member"
  | "apartments"
  | "apartment"
  | "activity"
  | "audit"
  | "support"
  | "notfound";

export interface Route {
  name: RouteName;
  id?: string;
  query: string;
  /** Sidebar section to highlight. */
  section: RouteName;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function parseRoute(hash: string): Route {
  const raw = hash.replace(/^#/, "") || "/";
  const [path, query = ""] = raw.split("?", 2);
  const parts = path.split("/").filter(Boolean);
  const r = (name: RouteName, section: RouteName = name, id?: string): Route => ({ name, id, query, section });
  if (parts.length === 0 || parts[0] === "overview") return r("overview");
  if (parts[0] === "members") {
    if (parts.length === 1) return r("members");
    return parts.length === 2 && UUID.test(parts[1]) ? r("member", "members", parts[1].toLowerCase()) : r("notfound", "members");
  }
  if (parts[0] === "apartments") {
    if (parts.length === 1) return r("apartments");
    return parts.length === 2 && UUID.test(parts[1]) ? r("apartment", "apartments", parts[1].toLowerCase()) : r("notfound", "apartments");
  }
  if (parts.length === 1 && (parts[0] === "activity" || parts[0] === "audit" || parts[0] === "support")) {
    return r(parts[0]);
  }
  return r("notfound", "overview");
}

export const NAV: { name: RouteName; label: string; href: string }[] = [
  { name: "overview", label: "Overview", href: "#/" },
  { name: "members", label: "Members", href: "#/members" },
  { name: "apartments", label: "Apartments", href: "#/apartments" },
  { name: "activity", label: "Activity", href: "#/activity" },
  { name: "audit", label: "Audit log", href: "#/audit" },
  { name: "support", label: "Support", href: "#/support" },
];
