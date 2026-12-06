import { api, type ActivityEvent, type GrowthDay, type Overview } from "../api";
import { activityKind, activityText, formatCount, relativeTime } from "../lib/format";
import { empty, h, loading, mount } from "../ui";
import { lineChart } from "./chart";
import { failure, type Ctx, type View } from "./context";

// Validated with the dataviz palette checker (coral / blue: all checks pass).
const USERS_COLOR = "#E86F4D";
const APARTMENTS_COLOR = "#3A7BD5";

function tile(label: string, value: number, hint?: string, href?: string) {
  const body = [
    h("span", { class: "tile-label" }, label),
    h("span", { class: "tile-value" }, formatCount(value)),
    hint ? h("span", { class: "tile-hint" }, hint) : null,
  ];
  return href ? h("a", { class: "tile", href }, ...body) : h("div", { class: "tile" }, ...body);
}

export function activityList(events: ActivityEvent[]) {
  if (events.length === 0) return empty("No activity yet");
  return h("ul", { class: "activity" }, ...events.map((e) =>
    h("li", { class: `activity-item kind-${activityKind(e.type)}` },
      h("span", { class: "activity-dot", "aria-hidden": "true" }),
      h("span", { class: "activity-text" },
        e.user_id ? h("a", { href: `#/members/${e.user_id}` }, activityText(e)) : activityText(e)),
      h("time", { class: "muted", datetime: e.at, title: new Date(e.at).toLocaleString() }, relativeTime(e.at)))));
}

export function overviewView(root: HTMLElement, ctx: Ctx): View {
  let first = true;
  const load = async () => {
    if (first) mount(root, loading("Loading platform overview…"));
    try {
      const [o, growth, recent] = await Promise.all([api.overview(), api.growth(90), api.activity(10)]);
      first = false;
      mount(root, render(o, growth, recent));
    } catch (err) {
      mount(root, failure(ctx, err, load));
    }
  };

  const render = (o: Overview, growth: GrowthDay[], recent: ActivityEvent[]) =>
    h("div", { class: "page" },
      h("header", { class: "page-head" },
        h("div", {}, h("h1", {}, "Overview"),
          h("p", { class: "muted" }, "Live figures from the ElliMate database. Updates automatically.")),
      ),
      h("div", { class: "tiles" },
        tile("Registered users", o.users_total, "Unique accounts", "#/members"),
        tile("Apartments", o.apartments_total, `+${o.apartments_new_30d} in 30 days`, "#/apartments"),
        tile("Apartment memberships", o.memberships_total, "People in an apartment"),
        tile("New users (7 days)", o.users_new_7d, `${o.users_new_today} today · ${o.users_new_30d} in 30 days`),
        tile("Without an apartment", o.users_without_apartment, "Registered, not joined", "#/members?noapt=1"),
        tile("Suspended accounts", o.users_suspended, `${o.users_total - o.users_suspended} active`, "#/members?status=suspended"),
      ),
      h("div", { class: "grid-2" },
        lineChart({
          title: "Registered users",
          unit: "users",
          color: USERS_COLOR,
          days: growth.map((d) => ({ day: d.day, total: d.users_total, added: d.new_users })),
        }),
        lineChart({
          title: "Apartments",
          unit: "apartments",
          color: APARTMENTS_COLOR,
          days: growth.map((d) => ({ day: d.day, total: d.apartments_total, added: d.new_apartments })),
        }),
      ),
      h("section", { class: "card" },
        h("div", { class: "card-head" }, h("h3", {}, "Recent activity"), h("a", { href: "#/activity" }, "See all →")),
        activityList(recent)),
    );

  void load();
  return { refresh: load };
}
