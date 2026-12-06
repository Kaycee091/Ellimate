import { api, type UserDetail } from "../api";
import {
  activityText,
  displayName,
  errorMessage,
  formatDate,
  formatDateTime,
  relativeTime,
} from "../lib/format";
import { avatar, copyButton, dialog, empty, h, loading, mount, roleBadge, statusBadge, toast } from "../ui";
import { failure, type Ctx, type View } from "./context";

function dl(rows: [string, Node | string][]) {
  return h("dl", { class: "details" }, ...rows.flatMap(([k, v]) => [h("dt", {}, k), h("dd", {}, v)]));
}

export function memberView(root: HTMLElement, ctx: Ctx, userId: string): View {
  const load = async () => {
    if (!root.hasChildNodes()) mount(root, loading("Loading member…"));
    try {
      mount(root, render(await api.getUser(userId)));
    } catch (err) {
      mount(root, failure(ctx, err, load));
    }
  };

  const suspend = async (u: UserDetail) => {
    const reason = h("textarea", {
      name: "reason", rows: 3, maxlength: 500, required: true,
      placeholder: "e.g. Repeated abuse reported by roommates",
    });
    const confirm = h("input", { name: "confirm", type: "checkbox" });
    const form = await dialog({
      title: `Suspend ${displayName(u.name)}?`,
      danger: true,
      confirmLabel: "Suspend account",
      body: [
        "They are signed out on every device, cannot sign in again, cannot see or change anything in their apartment and cannot join calls until you reactivate the account. Nothing is deleted.",
        h("label", { class: "field" }, h("span", {}, "Reason (recorded in the audit log)"), reason),
        h("label", { class: "check" }, confirm, h("span", {}, "I understand and want to suspend this account")),
      ],
      validate: () =>
        reason.value.trim().length < 3
          ? "Please give a reason (at least 3 characters)."
          : !confirm.checked
            ? "Tick the box to confirm."
            : null,
    });
    if (!form) return;
    try {
      await api.setStatus(u.id, "suspended", reason.value.trim());
      toast(`${displayName(u.name)} is suspended`);
      void load();
    } catch (err) {
      toast(errorMessage(err), "error");
    }
  };

  const reactivate = async (u: UserDetail) => {
    const form = await dialog({
      title: `Reactivate ${displayName(u.name)}?`,
      confirmLabel: "Reactivate account",
      body: ["They can sign in again and get their apartment access back. This is recorded in the audit log."],
    });
    if (!form) return;
    try {
      await api.setStatus(u.id, "active");
      toast(`${displayName(u.name)} is active again`);
      void load();
    } catch (err) {
      toast(errorMessage(err), "error");
    }
  };

  const render = (u: UserDetail) => {
    const isMe = u.id === ctx.me.user_id;
    const action = isMe
      ? h("p", { class: "muted small" }, "This is your account.")
      : u.is_super_admin
        ? h("p", { class: "muted small" }, "Super Admins cannot be suspended from the dashboard.")
        : u.status === "suspended"
          ? h("button", { class: "btn btn-primary", onclick: () => reactivate(u) }, "Reactivate account")
          : h("button", { class: "btn btn-danger", onclick: () => suspend(u) }, "Suspend account");

    return h("div", { class: "page" },
      h("a", { href: "#/members", class: "back" }, "← All members"),
      h("header", { class: "profile-head card" },
        avatar(u.name, u.avatar_url, u.email, 64),
        h("div", { class: "grow" },
          h("h1", {}, displayName(u.name),
            u.is_super_admin ? h("span", { class: "badge badge-super" }, "Super Admin") : null),
          h("p", { class: "muted" }, u.email ?? "—"),
          h("div", { class: "row" }, statusBadge(u.status),
            u.status === "suspended" && u.status_reason
              ? h("span", { class: "muted small" }, `Reason: ${u.status_reason}`) : null)),
        h("div", { class: "profile-actions" }, action)),

      h("div", { class: "grid-2" },
        h("section", { class: "card" }, h("h3", {}, "Account"),
          dl([
            ["User ID", h("span", { class: "mono-row" }, h("code", {}, u.id), copyButton(u.id))],
            ["Registered", formatDateTime(u.created_at)],
            ["Email confirmed", u.email_confirmed_at ? formatDate(u.email_confirmed_at) : "Not confirmed"],
            ["Last sign-in", u.last_sign_in_at ? `${relativeTime(u.last_sign_in_at)} (${formatDateTime(u.last_sign_in_at)})` : "Never"],
            ["Sign-in method", (u.sign_in_methods ?? []).join(", ") || "—"],
            ["Phones registered for alerts", String(u.devices_registered)],
            ["Status changed", u.status_changed_at ? formatDateTime(u.status_changed_at) : "—"],
          ])),
        h("section", { class: "card" }, h("h3", {}, "Apartment"),
          u.memberships.length === 0
            ? empty("Not in an apartment", "Registered but has not joined or created one.")
            : h("ul", { class: "plain" }, ...u.memberships.map((m) =>
                h("li", {}, h("a", { href: `#/apartments/${m.apartment_id}` }, m.apartment_name), " ",
                  roleBadge(m.role), h("span", { class: "muted small" }, ` since ${formatDate(m.joined_at)}`)))))),

      h("div", { class: "grid-2" },
        h("section", { class: "card" }, h("h3", {}, "Registration & membership history"),
          h("ul", { class: "timeline" },
            ...u.membership_history.map((e) => h("li", {},
              h("span", {}, activityText({ type: e.action, user_name: u.name, apartment_name: e.apartment_name })),
              h("time", { class: "muted small" }, formatDateTime(e.at)))),
            h("li", {}, h("span", {}, "Registered"), h("time", { class: "muted small" }, formatDateTime(u.created_at))))),
        h("section", { class: "card" }, h("h3", {}, "Administration history"),
          u.audit.length === 0
            ? empty("No administration actions")
            : h("ul", { class: "timeline" }, ...u.audit.map((a) => h("li", {},
                h("span", {}, activityText({ type: a.action, user_name: u.name }),
                  typeof a.details?.reason === "string" && a.details.reason
                    ? h("span", { class: "muted small" }, ` — ${a.details.reason}`) : null),
                h("time", { class: "muted small" }, `${formatDateTime(a.at)} · ${a.actor ?? "system"}`)))))),
    );
  };

  void load();
  return { refresh: load };
}
