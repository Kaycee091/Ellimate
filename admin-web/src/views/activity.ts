import { api, type ActivityEvent, type AuditRow } from "../api";
import { activityText, displayName, formatDateTime, supportStatusLabel } from "../lib/format";
import { empty, h, loading, mount, pager } from "../ui";
import { failure, type Ctx, type View } from "./context";
import { activityList } from "./overview";

const PAGE = 50;

export function activityView(root: HTMLElement, ctx: Ctx): View {
  let events: ActivityEvent[] = [];
  const list = h("div", {});
  const more = h("button", { class: "btn btn-ghost", type: "button" }, "Load older");

  const loadFirst = async () => {
    if (events.length === 0) mount(list, loading("Loading activity…"));
    try {
      events = await api.activity(PAGE);
      draw();
    } catch (err) {
      mount(list, failure(ctx, err, loadFirst));
    }
  };
  const draw = () => {
    more.hidden = events.length < PAGE;
    mount(list, activityList(events));
  };
  more.addEventListener("click", async () => {
    more.disabled = true;
    try {
      const older = await api.activity(PAGE, events[events.length - 1]?.at);
      events = events.concat(older);
      draw();
      more.hidden = older.length < PAGE;
    } catch (err) {
      mount(list, failure(ctx, err, loadFirst));
    } finally {
      more.disabled = false;
    }
  });

  mount(root, h("div", { class: "page" },
    h("header", { class: "page-head" }, h("div", {}, h("h1", {}, "Activity"),
      h("p", { class: "muted" }, "Registrations, new apartments, people joining or leaving, and administration. No messages or other private content."))),
    h("section", { class: "card" }, list, h("div", { class: "center" }, more))));
  void loadFirst();
  return { refresh: loadFirst };
}

export function auditView(root: HTMLElement, ctx: Ctx): View {
  let offset = 0;
  const box = h("div", {});
  const load = async () => {
    if (!box.hasChildNodes()) mount(box, loading("Loading audit log…"));
    try {
      const page = await api.auditLog(PAGE, offset);
      mount(box, table(page.rows), pager(page.total, PAGE, offset, (o) => {
        offset = o;
        void load();
      }));
    } catch (err) {
      mount(box, failure(ctx, err, load));
    }
  };
  const table = (rows: AuditRow[]) =>
    rows.length === 0 ? empty("No administration actions yet") :
      h("div", { class: "table-scroll" }, h("table", { class: "data-table" },
        h("thead", {}, h("tr", {}, h("th", {}, "When"), h("th", {}, "Action"), h("th", {}, "By"), h("th", {}, "Reason / note"))),
        h("tbody", {}, ...rows.map((r) => h("tr", {},
          h("td", { "data-label": "When" }, formatDateTime(r.at)),
          h("td", { "data-label": "Action" },
            r.target_user_id
              ? h("a", { href: `#/members/${r.target_user_id}` }, activityText({ type: r.action, user_name: r.target_name }))
              : activityText({ type: r.action, user_name: displayName(r.target_name) })),
          h("td", { "data-label": "By" }, r.actor ?? "—"),
          h("td", { "data-label": "Reason" },
            auditNote(r)))))));

  mount(root, h("div", { class: "page" },
    h("header", { class: "page-head" }, h("div", {}, h("h1", {}, "Audit log"),
      h("p", { class: "muted" }, "Every administration action, permanently recorded. Entries cannot be edited or deleted."))),
    h("section", { class: "card" }, box)));
  void load();
  return { refresh: load };
}

/** The "Reason / note" cell: the suspension reason, or for support
 *  requests the status change (the internal note itself is never logged). */
function auditNote(r: AuditRow): string {
  if (r.action === "support_request_updated") {
    const from = supportStatusLabel(r.details?.previous_status as string | undefined);
    const to = supportStatusLabel(r.details?.status as string | undefined);
    return from === to ? `Status ${to}; note edited` : `Status ${from} → ${to}`;
  }
  return String((r.details?.reason as string | undefined) ?? (r.details?.note as string | undefined) ?? "—");
}
