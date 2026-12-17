"""Writes docs/diagrams/architecture.drawio (9 pages). Run: python scripts/generate_diagrams.py
Export: draw.io -x -f png -p <page, from 1> -o docs/diagrams/<n>.png docs/diagrams/architecture.drawio
"""

import pathlib
from xml.sax.saxutils import escape

OUT = pathlib.Path(__file__).resolve().parent.parent / "docs" / "diagrams" / "architecture.drawio"

# One color meaning on every page
OURS = "#1971C2"  # built in this repo
EXT = "#E8590C"  # outside systems and people's tools
DATA = "#2B8A3E"  # data stores, queues, caches
INFRA = "#495057"  # hosting, CI, network
RED = "#C92A2A"  # failure path
GREY = "#868E96"
FILL = {OURS: "#E7F5FF", EXT: "#FFF4E6", DATA: "#EBFBEE", INFRA: "#F1F3F5", RED: "#FFF5F5"}

# AWS architecture icon colors (official categories)
AWS_COMPUTE = "#ED7100"
AWS_DB = "#C925D1"
AWS_STORAGE = "#7AA116"
AWS_NET = "#8C4FFF"
AWS_SEC = "#DD344C"
AWS_MGMT = "#E7157B"
AWS_APP = "#E7157B"


class Page:
    def __init__(self, key, name, w=1500, h=900):
        self.key, self.name, self.w, self.h = key, name, w, h
        self.cells, self.n = [], 1

    def id(self):
        self.n += 1
        return f"{self.key}{self.n}"

    def add(self, style, value="", x=0, y=0, w=120, h=60, parent="1", edge=False, src=None, tgt=None, points=None):
        cid = self.id()
        a = f'id="{cid}" value="{escape(value, {chr(34): "&quot;"})}" style="{style}" parent="{parent}"'
        if edge:
            a += ' edge="1"' + (f' source="{src}"' if src else "") + (f' target="{tgt}"' if tgt else "")
            pts = ""
            if points:
                pts = '<Array as="points">' + "".join(f'<mxPoint x="{px}" y="{py}"/>' for px, py in points) + "</Array>"
            geo = f'<mxGeometry relative="1" as="geometry">{pts}</mxGeometry>'
        else:
            a += ' vertex="1"'
            geo = f'<mxGeometry x="{x}" y="{y}" width="{w}" height="{h}" as="geometry"/>'
        self.cells.append(f"<mxCell {a}>{geo}</mxCell>")
        return cid

    def title(self, text, sub=""):
        self.add("text;html=1;fontSize=20;fontStyle=1;align=left;verticalAlign=middle;", text, 40, 16, 1000, 32)
        if sub:
            self.add(
                "text;html=1;fontSize=12;fontColor=#495057;align=left;verticalAlign=middle;", sub, 40, 46, 1300, 22
            )

    def box(self, label, x, y, w, h, color, bold=False, size=12):
        return self.add(
            f"rounded=1;arcSize=8;html=1;whiteSpace=wrap;fillColor={FILL.get(color, '#FFFFFF')};strokeColor={color};"
            f"strokeWidth=1.5;fontSize={size};{'fontStyle=1;' if bold else ''}",
            label,
            x,
            y,
            w,
            h,
        )

    def db(self, label, x, y, w=120, h=74, color=DATA):
        return self.add(
            f"shape=cylinder3;boundedLbl=1;backgroundOutline=1;size=10;html=1;whiteSpace=wrap;fillColor={FILL[color]};"
            f"strokeColor={color};strokeWidth=1.5;fontSize=11;",
            label,
            x,
            y,
            w,
            h,
        )

    def queue(self, label, x, y, w=150, h=48):
        return self.add(
            f"shape=mxgraph.basic.layered_rect;dx=8;html=1;whiteSpace=wrap;fillColor={FILL[DATA]};strokeColor={DATA};"
            "strokeWidth=1.5;fontSize=11;",
            label,
            x,
            y,
            w,
            h,
        )

    def redis(self, label, x, y, size=54):
        # Official Redis logo shape from the draw.io "mscae" / "cisco" set is not stable; use the AWS ElastiCache icon.
        return self.aws("elasticache_for_redis", label, x, y, AWS_DB, size)

    def group(self, label, x, y, w, h, color, dashed=True):
        return self.add(
            f"rounded=1;arcSize=3;html=1;fillColor=none;{'dashed=1;' if dashed else ''}strokeColor={color};strokeWidth=2;"
            f"verticalAlign=top;align=left;spacingLeft=10;spacingTop=4;fontStyle=1;fontColor={color};fontSize=12;",
            label,
            x,
            y,
            w,
            h,
        )

    def aws_group(self, kind, label, x, y, w, h, stroke, dashed=False):
        icons = {
            "cloud": "group_aws_cloud_alt",
            "region": "group_region",
            "vpc": "group_vpc2",
            "public": "group_security_group",
            "private": "group_security_group",
            "az": None,
        }
        icon = icons.get(kind)
        style = (
            f"points=[];outlineConnect=0;html=1;whiteSpace=wrap;fontSize=12;fontStyle=1;container=1;collapsible=0;"
            f"recursiveResize=0;shape=mxgraph.aws4.group;grIcon=mxgraph.aws4.{icon};strokeColor={stroke};fillColor=none;"
            f"verticalAlign=top;align=left;spacingLeft=30;fontColor={stroke};{'dashed=1;' if dashed else 'dashed=0;'}"
            if icon
            else f"rounded=0;html=1;fillColor=none;dashed=1;strokeColor={stroke};verticalAlign=top;align=center;fontColor={stroke};fontSize=12;fontStyle=1;"
        )
        return self.add(style, label, x, y, w, h)

    def aws(self, res, label, x, y, color, size=54):
        return self.add(
            f"sketch=0;outlineConnect=0;fontColor=#232F3E;gradientColor=none;fillColor={color};strokeColor=#ffffff;dashed=0;"
            f"verticalLabelPosition=bottom;verticalAlign=top;align=center;html=1;fontSize=11;fontStyle=0;aspect=fixed;"
            f"shape=mxgraph.aws4.resourceIcon;resIcon=mxgraph.aws4.{res};labelBackgroundColor=#FFFFFF;",
            label,
            x,
            y,
            size,
            size,
        )

    def person(self, label, x, y):
        return self.add(
            "shape=umlActor;verticalLabelPosition=bottom;verticalAlign=top;html=1;outlineConnect=0;fontSize=12;"
            "strokeColor=#343A40;fillColor=#FFFFFF;",
            label,
            x,
            y,
            30,
            56,
        )

    def arrow(self, s, t, label="", color=GREY, dashed=False, points=None, both=False):
        return self.add(
            f"edgeStyle=orthogonalEdgeStyle;rounded=1;html=1;endArrow=block;endFill=1;strokeColor={color};strokeWidth=1.5;"
            f"fontSize=10;labelBackgroundColor=#FFFFFF;{'dashed=1;' if dashed else ''}{'startArrow=block;startFill=1;' if both else ''}",
            label,
            edge=True,
            src=s,
            tgt=t,
            points=points,
        )

    def line(self, s, t, label=""):
        return self.add(
            f"endArrow=none;html=1;strokeColor={GREY};fontSize=10;labelBackgroundColor=#FFFFFF;",
            label,
            edge=True,
            src=s,
            tgt=t,
        )

    def text(self, label, x, y, w=300, h=24, size=11, bold=False, color="#212529", align="left"):
        return self.add(
            f"text;html=1;whiteSpace=wrap;align={align};verticalAlign=middle;fontSize={size};fontColor={color};"
            f"{'fontStyle=1;' if bold else ''}",
            label,
            x,
            y,
            w,
            h,
        )

    def legend(self, x, y):
        self.text("Legend", x, y, 120, 20, 12, True)
        for i, (c, t) in enumerate(
            [
                (OURS, "Built in this repo"),
                (EXT, "Outside system / user tool"),
                (DATA, "Data store / queue / cache"),
                (INFRA, "Hosting / CI / network"),
                (RED, "Failure path"),
            ]
        ):
            self.add(
                f"rounded=1;html=1;fillColor={FILL[c]};strokeColor={c};strokeWidth=1.5;", "", x, y + 26 + i * 22, 16, 14
            )
            self.text(t, x + 24, y + 21 + i * 22, 190, 22, 11)

    def table(self, title, fields, x, y, color=DATA, w=240):
        h = 26 + 16 * len(fields)
        cid = self.add(
            f"swimlane;fontStyle=1;startSize=26;fillColor={FILL.get(color, '#fff')};strokeColor={color};html=1;fontSize=12;",
            title,
            x,
            y,
            w,
            h,
        )
        self.add(
            "text;html=1;align=left;verticalAlign=top;spacingLeft=6;fontSize=10;whiteSpace=wrap;",
            "<br>".join(fields),
            0,
            26,
            w,
            h - 26,
            parent=cid,
        )
        return cid

    def az(self, path, label, x, y, size=50):
        return self.add(
            f"image;aspect=fixed;html=1;points=[];align=center;fontSize=11;image=img/lib/azure2/{path}.svg;"
            "verticalLabelPosition=bottom;verticalAlign=top;labelBackgroundColor=#FFFFFF;",
            label,
            x,
            y,
            size,
            size,
        )

    def phone(self, label, x, y, color=OURS):
        return self.add(
            f"shape=mxgraph.android.phone2;strokeWidth=2;html=1;fillColor={FILL[color]};strokeColor={color};"
            "verticalLabelPosition=bottom;verticalAlign=top;fontSize=11;whiteSpace=wrap;",
            label,
            x,
            y,
            50,
            90,
        )

    def state(self, label, x, y, color=OURS, w=150, h=50):
        return self.add(
            f"rounded=1;arcSize=30;html=1;whiteSpace=wrap;fillColor={FILL[color]};strokeColor={color};fontSize=11;",
            label,
            x,
            y,
            w,
            h,
        )

    def dot(self, x, y):
        return self.add("ellipse;html=1;fillColor=#212529;strokeColor=none;", "", x, y, 20, 20)

    def xml(self):
        edges = [c for c in self.cells if 'edge="1"' in c]
        others = [c for c in self.cells if 'edge="1"' not in c]
        body = '<mxCell id="0"/><mxCell id="1" parent="0"/>' + "".join(edges + others)
        return (
            f'<diagram id="{self.key}" name="{escape(self.name)}"><mxGraphModel dx="{self.w}" dy="{self.h}" grid="1" gridSize="10" '
            f'guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="{self.w}" '
            f'pageHeight="{self.h}" math="0" shadow="0"><root>{body}</root></mxGraphModel></diagram>'
        )


pages = []


def msg(p, xs, a, b, label, y, color="#212529"):
    p.add(
        f"endArrow=block;endFill=1;html=1;strokeColor={color};fontSize=10;labelBackgroundColor=#FFFFFF;verticalAlign=bottom;fontColor={color};",
        label,
        edge=True,
    )
    p.cells[-1] = p.cells[-1].replace(
        '<mxGeometry relative="1" as="geometry"></mxGeometry>',
        f'<mxGeometry relative="1" as="geometry"><mxPoint x="{xs[a]}" y="{y}" as="sourcePoint"/><mxPoint x="{xs[b]}" y="{y}" as="targetPoint"/></mxGeometry>'
        if a != b
        # A call to itself: a short loop to the right of the lifeline.
        else f'<mxGeometry relative="1" as="geometry"><mxPoint x="{xs[a]}" y="{y - 8}" as="sourcePoint"/><mxPoint x="{xs[a]}" y="{y + 8}" as="targetPoint"/>'
        f'<Array as="points"><mxPoint x="{xs[a] + 40}" y="{y - 8}"/><mxPoint x="{xs[a] + 40}" y="{y + 8}"/></Array></mxGeometry>',
    )


def lifelines(p, cols, top=90, gap=270, x0=60, height=780):
    xs = []
    for i, (n, c) in enumerate(cols):
        x = x0 + i * gap
        xs.append(x + 90)
        p.box(f"<b>{n}</b>", x, top, 180, 40, c)
        p.add(
            f"line;strokeWidth=1;direction=south;html=1;dashed=1;strokeColor={GREY};", "", x + 89, top + 40, 2, height
        )
    return xs



# 1 Context
p = Page("ctx", "1 System context", 1500, 640)
p.title("System context", "Multi-tenant SaaS: tenants send events, see usage and audit, pay per use")
cust = p.person("Tenant admin", 80, 130)
machine = p.box("Tenant's servers<br>(API keys)", 80, 360, 200, 70, EXT)
sys_ = p.box("<b>SaaS platform</b><br>ingest, metering, billing,<br>audit, dashboard", 560, 230, 280, 110, OURS, size=13)
kc = p.box("Keycloak<br>(user identity)", 1120, 130, 180, 60, EXT)
stripe = p.box("Stripe<br>(metered billing)", 1120, 270, 180, 60, EXT)
p.arrow(cust, sys_, "manage tenant, read dashboard")
p.arrow(machine, sys_, "POST events (API key)")
p.arrow(kc, sys_, "OIDC login", dashed=True)
p.arrow(sys_, stripe, "usage, subscriptions")
pages.append(p)

# 2 Containers
p = Page("cont", "2 Containers", 1800, 860)
p.title("Containers", "Rust on the hot path; TypeScript control plane and dashboard; one RLS Postgres")
web = p.box("<b>web</b> (Next.js)<br>dashboard, Keycloak login", 60, 140, 240, 80, OURS)
cp = p.box("<b>control-plane</b> (Fastify)<br>tenants, keys, billing, audit", 60, 320, 240, 90, OURS)
ing = p.box("<b>ingest</b> (Rust, axum)<br>API key, quota, event+outbox<br>one round trip", 60, 520, 240, 100, OURS)
wk = p.box("<b>worker</b> (Rust)<br>outbox relay + CQRS projector", 60, 700, 240, 80, OURS)
pg = p.db("<b>Postgres</b><br>RLS shared schema<br>(saas_app / saas_worker)", 560, 380, 190, 120)
rp = p.box("<b>Redpanda</b><br>event bus", 560, 620, 190, 70, INFRA)
kc = p.box("Keycloak", 1050, 140, 150, 60, EXT)
stripe = p.box("Stripe", 1050, 300, 150, 60, EXT)
p.arrow(web, cp, "REST (+ user token)")
p.arrow(web, kc, "OIDC", dashed=True, points=[(180, 110)])
p.arrow(cp, pg, "RLS (SET tenant)")
p.arrow(cp, stripe, "billing", dashed=True)
p.arrow(ing, pg, "ingest_event()")
p.arrow(wk, pg, "claim outbox,\nwrite read models", points=[(180, 440), (655, 440)])
p.arrow(wk, rp, "publish", color=DATA)
p.arrow(rp, wk, "consume", color=DATA, points=[(655, 760), (180, 760)])
p.arrow(pg, rp, "", dashed=True)
pages.append(p)

# 3 Deployment
p = Page("dep", "3 Deployment", 1600, 720)
p.title("Deployment (AWS)", "Fargate services behind an ALB; RDS Postgres Multi-AZ; MSK Serverless bus")
p.group("VPC (2 AZs)", 40, 100, 1100, 560, INFRA)
p.box("ALB", 80, 300, 120, 60, INFRA)
p.group("Private subnets, ECS Fargate", 260, 150, 600, 360, OURS)
for i, (t, n) in enumerate([("ingest (2-20)", OURS), ("control-plane (2-4)", OURS), ("web (2-4)", OURS), ("worker (1-4)", OURS)]):
    p.box(t, 300 + (i % 2) * 260, 210 + (i // 2) * 130, 220, 70, n)
p.db("RDS Postgres 18<br>Multi-AZ", 920, 200, 160, 90)
p.box("MSK Serverless<br>(Kafka, IAM auth)", 920, 340, 180, 70, INFRA)
p.box("Secrets Manager", 920, 450, 180, 50, INFRA)
p.box("Stripe, Keycloak", 1200, 300, 180, 60, EXT)
pages.append(p)

# 4 Data flow
p = Page("df", "4 Data flow", 1800, 440)
p.title("Data flow: an event to usage and billing")
prev = None
for i, (t, c) in enumerate([("Tenant POST<br>/v1/events", EXT), ("ingest: auth<br>+ quota", OURS), ("event + outbox<br>(one tx)", OURS), ("relay -> Redpanda", DATA),
                            ("projector", OURS), ("usage_counter<br>(CQRS)", OURS), ("dashboard", OURS), ("Stripe meter<br>events", EXT)]):
    b = p.box(t, 20 + i * 220, 170, 190, 70, c)
    if prev:
        p.arrow(prev, b, "")
    prev = b
pages.append(p)

# 5 Sequence
p = Page("seq", "5 Sequence", 1800, 820)
p.title("Sequence: ingest, then outbox to read models")
xs = lifelines(p, [("Tenant", EXT), ("ingest (Rust)", OURS), ("Postgres", INFRA), ("worker", OURS), ("Redpanda", INFRA)], gap=320, height=700)
y = 160
for a, b, label in [(0, 1, "POST /v1/events (API key)"), (1, 1, "verify key (cached)"), (1, 2, "ingest_event(): quota, event, outbox"),
                    (2, 1, "202 / 429 over quota"), (1, 0, "accepted"),
                    (3, 2, "claim outbox (SKIP LOCKED)"), (3, 4, "publish"), (4, 3, "consume"), (3, 2, "usage_counter += 1, audit (idempotent)")]:
    msg(p, xs, a, b, label, y)
    y += 48
y += 10
p.text("<b>Guarantees</b>", 60, y, 300, 24, color=DATA)
for a, b, label in [(2, 2, "RLS: every statement scoped to the tenant"), (2, 2, "idempotency_key: a retried send counts once"), (3, 3, "projection_applied: exactly-once effect")]:
    y += 40
    msg(p, xs, a, b, label, y, DATA)
pages.append(p)

# 6 Use cases
p = Page("uc", "6 Use cases", 1300, 620)
p.title("Use cases")
adm = p.person("Tenant admin", 80, 150)
svc = p.person("Tenant's server", 80, 440)
p.group("SaaS platform", 320, 90, 700, 500, OURS)
uc = {}
for i, (k, label) in enumerate([("signup", "Sign up a tenant"), ("keys", "Create / revoke keys"), ("usage", "See usage"), ("audit", "Read the audit log"),
                                ("bill", "Subscribe & pay"), ("send", "Send events"), ("quota", "Hit quota -> 429")]):
    uc[k] = p.add("ellipse;whiteSpace=wrap;html=1;fillColor=#E7F5FF;strokeColor=#1971C2;fontSize=12;", label, 380 + (i % 2) * 300, 130 + (i // 2) * 115, 230, 54)
for k in ("signup", "keys", "usage", "audit", "bill"):
    p.line(adm, uc[k])
for k in ("send", "quota"):
    p.line(svc, uc[k])
pages.append(p)

# 7 Modules
p = Page("mod", "7 Modules", 1500, 540)
p.title("Modules")
m = {}
for k, label, x, y, c in [("ing", "ingest/src/main.rs<br>+ auth.rs", 60, 120, OURS), ("wk", "worker/src/main.rs<br>+ route.rs", 60, 300, OURS),
                          ("cp", "control-plane/src<br>server, db, auth, keys, billing", 420, 120, OURS), ("web", "web/app<br>dashboard, proxy, auth", 420, 300, OURS),
                          ("db", "db/migrations<br>RLS, functions", 820, 120, INFRA), ("test", "db/test, scripts/*_test.sh", 820, 300, GREY),
                          ("infra", "infra/aws (Terraform)", 1160, 120, INFRA)]:
    m[k] = p.box(label, x, y, 280, 70, c)
for a_, b_ in [("ing", "db"), ("wk", "db"), ("cp", "db"), ("web", "cp")]:
    p.arrow(m[a_], m[b_], "")
pages.append(p)

# 8 Data model
p = Page("erd", "8 Data model", 1500, 640)
p.title("Data model", "Every tenant-scoped table has RLS; global config has none")
p.table("plan", ["id PK", "monthly_quota", "stripe_price_id"], 60, 100, color=GREY)
p.table("tenant (RLS)", ["id PK", "slug UNIQUE, name", "plan_id FK", "status", "stripe_customer/subscription"], 60, 300)
p.table("app_user (RLS)", ["id PK", "tenant_id FK", "email, keycloak_sub", "role"], 480, 100)
p.table("api_key (RLS)", ["id PK", "tenant_id FK", "prefix UNIQUE, hash", "revoked_at"], 480, 320)
p.table("event (RLS)", ["(tenant_id, id) PK", "type, payload", "idempotency_key UNIQUE/tenant"], 900, 100)
p.table("outbox (RLS)", ["id PK", "tenant_id FK", "event_type, payload", "published_at"], 900, 300)
p.table("usage_counter / quota_state / audit_log (RLS)", ["read models + sync quota", "built by the projector"], 900, 480, color=DATA)
pages.append(p)

# 9 State machines
p = Page("st", "9 State machines", 1500, 520)
p.title("State machines", "A tenant, an outbox row, and an API key")
d = p.dot(40, 150)
t1 = p.state("active", 90, 135, DATA)
t2 = p.state("suspended", 320, 135)
t3 = p.state("cancelled", 560, 135, RED)
p.arrow(d, t1, "signup")
p.arrow(t1, t2, "payment failed")
p.arrow(t2, t1, "payment ok", dashed=True, points=[(395, 95), (165, 95)])
p.arrow(t1, t3, "cancel")
o0 = p.dot(40, 320)
o1 = p.state("unpublished", 90, 305)
o2 = p.state("published", 340, 305, DATA)
o3 = p.state("projected once", 590, 305, DATA)
p.arrow(o0, o1, "written in tx")
p.arrow(o1, o2, "relay -> Redpanda")
p.arrow(o2, o3, "projector (idempotent)")
k0 = p.dot(830, 320)
k1 = p.state("active", 880, 305, DATA)
k2 = p.state("revoked", 1120, 305, RED)
p.arrow(k0, k1, "mint")
p.arrow(k1, k2, "revoke")
pages.append(p)

OUT.parent.mkdir(parents=True, exist_ok=True)
OUT.write_text('<mxfile host="generate_diagrams.py">' + "".join(pg.xml() for pg in pages) + "</mxfile>\n", encoding="utf-8")
print(f"{OUT}: {len(pages)} pages")
