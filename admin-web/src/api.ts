// Talks to Supabase with the public anon key and the admin's own session.
// Every call is an admin_* database function that checks, on the server,
// that the signed-in account is a Super Admin. The browser never sends a
// role, never sees the service-role key and never reads tables directly.
import { createClient, type RealtimeChannel, type Session } from "@supabase/supabase-js";
import type { AccountStatus, MemberFilters, Role, SupportStatus } from "./lib/format";
import { memberQuery } from "./lib/format";

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const anon = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;
export const configured = Boolean(url && anon);

export const supabase = createClient(url ?? "https://invalid.supabase.co", anon ?? "invalid", {
  auth: {
    // The session ends when the browser tab is closed.
    storage: window.sessionStorage,
    storageKey: "ellimate-admin-auth",
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: false,
  },
});

export interface Membership {
  apartment_id: string;
  apartment_name: string;
  role: Role;
  joined_at: string;
}

export interface UserRow {
  id: string;
  email: string | null;
  name: string | null;
  avatar_url: string | null;
  created_at: string;
  last_sign_in_at: string | null;
  status: AccountStatus;
  is_super_admin: boolean;
  memberships: Membership[];
}

export interface Paged<T> {
  total: number;
  limit: number;
  offset: number;
  rows: T[];
}

export interface Overview {
  users_total: number;
  users_new_today: number;
  users_new_7d: number;
  users_new_30d: number;
  users_without_apartment: number;
  users_suspended: number;
  apartments_total: number;
  apartments_new_30d: number;
  memberships_total: number;
  super_admins: number;
  generated_at: string;
}

export interface GrowthDay {
  day: string;
  new_users: number;
  new_apartments: number;
  users_total: number;
  apartments_total: number;
}

export interface ActivityEvent {
  at: string;
  type: string;
  user_id?: string | null;
  user_name?: string | null;
  apartment_id?: string | null;
  apartment_name?: string | null;
  actor?: string | null;
}

export interface UserDetail extends UserRow {
  email_confirmed_at: string | null;
  sign_in_methods: string[];
  status_reason: string | null;
  status_changed_at: string | null;
  devices_registered: number;
  membership_history: { at: string; action: string; apartment_id: string; apartment_name: string | null }[];
  audit: { at: string; action: string; actor: string | null; details: Record<string, unknown> }[];
}

export interface ApartmentRow {
  id: string;
  name: string;
  created_at: string;
  member_count: number;
  status: "active" | "empty";
  main_admin: { id: string; name: string | null; email: string | null } | null;
}

export interface ApartmentDetail {
  id: string;
  name: string;
  created_at: string;
  invite_active: boolean;
  main_admin_id: string | null;
  members: {
    user_id: string;
    name: string | null;
    email: string | null;
    avatar_url: string | null;
    role: Role;
    joined_at: string;
    status: AccountStatus;
  }[];
  membership_history: { at: string; action: string; user_id: string | null; user_name: string | null }[];
}

export interface AuditRow {
  id: number;
  at: string;
  action: string;
  actor: string | null;
  target_user_id: string | null;
  target_name: string | null;
  details: Record<string, unknown>;
}

export interface SupportRequest {
  id: string;
  created_at: string;
  updated_at: string;
  category: string;
  subject: string;
  message: string;
  status: SupportStatus;
  admin_note: string | null;
  app_version: string | null;
  closed_at: string | null;
  user_id: string;
  user_email: string | null;
  user_name: string | null;
  apartment_id: string | null;
  apartment_name: string | null;
}

export interface SupportPage extends Paged<SupportRequest> {
  open: number;
  in_progress: number;
}

export interface Me {
  is_platform_admin: boolean;
  user_id?: string;
  email?: string;
  name?: string | null;
  avatar_url?: string | null;
}

async function rpc<T>(fn: string, params: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await supabase.rpc(fn, params);
  if (error) throw error;
  return data as T;
}

export const api = {
  whoami: () => rpc<Me>("admin_whoami"),
  overview: () => rpc<Overview>("admin_overview"),
  growth: (days = 90) => rpc<GrowthDay[]>("admin_growth", { p_days: days }),
  listUsers: (f: MemberFilters, limit: number, offset: number) =>
    rpc<Paged<UserRow>>("admin_list_users", memberQuery(f, limit, offset)),
  getUser: (id: string) => rpc<UserDetail>("admin_get_user", { p_user_id: id }),
  listApartments: (search: string, limit: number, offset: number) =>
    rpc<Paged<ApartmentRow>>("admin_list_apartments", {
      p_search: search.trim() || null,
      p_limit: limit,
      p_offset: offset,
    }),
  getApartment: (id: string) => rpc<ApartmentDetail>("admin_get_apartment", { p_apartment_id: id }),
  activity: (limit = 50, before?: string) =>
    rpc<ActivityEvent[]>("admin_activity", { p_limit: limit, p_before: before ?? null }),
  auditLog: (limit: number, offset: number) =>
    rpc<{ total: number; rows: AuditRow[] }>("admin_audit_log", { p_limit: limit, p_offset: offset }),
  listSupport: (status: SupportStatus | "", search: string, limit: number, offset: number) =>
    rpc<SupportPage>("admin_list_support_requests", {
      p_status: status || null,
      p_search: search.trim() || null,
      p_limit: limit,
      p_offset: offset,
    }),
  updateSupport: (id: string, status: SupportStatus, note: string) =>
    rpc<{ id: string; status: SupportStatus; changed: boolean }>("admin_update_support_request", {
      p_id: id,
      p_status: status,
      p_note: note.trim() || null,
    }),
  setStatus: (userId: string, status: AccountStatus, reason?: string) =>
    rpc<{ user_id: string; status: AccountStatus; changed: boolean }>("admin_set_account_status", {
      p_user_id: userId,
      p_status: status,
      p_reason: reason ?? null,
    }),
};

export async function currentSession(): Promise<Session | null> {
  const { data } = await supabase.auth.getSession();
  return data.session;
}

/** Live "something changed" pings (private topic; Super Admins only). */
export function subscribePlatformChanges(onChange: () => void): RealtimeChannel {
  return supabase
    .channel("platform-admin", { config: { private: true } })
    .on("broadcast", { event: "changed" }, () => onChange())
    .subscribe();
}
