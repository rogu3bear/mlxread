import { describe, expect, mock, test } from "bun:test";
import { readFile } from "node:fs/promises";

class TestEmailMessage {
  constructor(from, to, raw) {
    this.from = from;
    this.to = to;
    this.raw = raw;
  }
}

mock.module("cloudflare:email", () => ({ EmailMessage: TestEmailMessage }));

const worker = (await import("./index.js")).default;

describe("MLXRead public contact routing", () => {
  test("contact notifications use the public role and external Reply-To", async () => {
    const sent = [];
    const response = await worker.fetch(
      new Request("https://api.example/contact", {
        method: "POST",
        headers: {
          "content-type": "application/json",
          origin: "https://mlxread.com",
        },
        body: JSON.stringify({
          name: "Example Sender",
          email: "sender@example.net",
          topic: "general",
          message: "A bounded contact message.",
          company: "",
        }),
      }),
      {
        FROM_EMAIL: "noreply@mlxread.com",
        PUBLIC_CONTACT_EMAIL: "info@mlxread.com",
        ALLOWED_ORIGIN: "https://mlxread.com",
        EMAIL: { send: async (message) => sent.push(message) },
      },
    );

    expect(response.status).toBe(200);
    expect(sent).toHaveLength(1);
    expect(sent[0].from).toBe("noreply@mlxread.com");
    expect(sent[0].to).toBe("info@mlxread.com");
    expect(sent[0].raw).toContain("Reply-To: <sender@example.net>");
  });

  test("tracked Worker configuration contains no private operator destination", async () => {
    const config = await readFile(new URL("../wrangler.jsonc", import.meta.url), "utf8");
    expect(config).toContain('"destination_address": "info@mlxread.com"');
    expect(config).toContain('"PUBLIC_CONTACT_EMAIL": "info@mlxread.com"');
    expect(config).not.toContain("james@");
  });
});

describe("shared outbound capacity", () => {
  const grant = "b".repeat(32);
  const key = "control/outbound-v1.json";
  function setup(patch = {}) {
    const now = Date.now();
    let data = { grant, limit: 1, starts: now - 1000, expires: now + 60000, spent: [], ...patch };
    const sent = [];
    let version = 1;
    let stored = 0;
    const env = {
      FROM_EMAIL: "noreply@mlxread.com",
      PUBLIC_CONTACT_EMAIL: "info@mlxread.com",
      MAIL_BUDGET: grant + ":1",
      EMAIL: { send: async (message) => sent.push(message) },
      REPORTS: {
        async get(k) {
          if (k !== key) return null;
          const snapshot = structuredClone(data);
          return { etag: String(version), json: async () => snapshot };
        },
        async put(k, body, options) {
          if (k.startsWith("reports/")) { stored++; return {}; }
          if (k !== key || options.onlyIf?.etagMatches !== String(version)) return null;
          data = JSON.parse(body);
          version++;
          return { etag: String(version) };
        },
      },
    };
    return { env, sent, state: () => data, stored: () => stored };
  }
  function contact(env, company = "") {
    return worker.fetch(new Request("https://api.example/contact", {
      method: "POST",
      body: JSON.stringify({ email: "test@example.net", message: "Please help", company }),
    }), env);
  }
  function report(env) {
    const form = new FormData();
    form.set("bundle", new Blob(["fake report"]), "report.zip");
    return worker.fetch(new Request("https://api.example/report", {
      method: "POST", body: form,
    }), env);
  }

  test("the last unit can be spent once across concurrent form and report requests", async () => {
    const sim = setup();
    const results = await Promise.all([contact(sim.env), report(sim.env), contact(sim.env)]);
    expect(results.map(r => r.status).sort()).toEqual([200, 503, 503]);
    expect(sim.sent).toHaveLength(1);
    expect(sim.state().spent).toHaveLength(1);
    expect(JSON.stringify(sim.state())).not.toContain("@");
    expect((await report({ ...sim.env })).status).toBe(503);
    expect(sim.stored()).toBe(results[1].status === 200 ? 1 : 0);
  });

  test("valid reports retain their attachment and use the same capacity as contact", async () => {
    const sim = setup();
    expect((await report(sim.env)).status).toBe(200);
    expect(sim.stored()).toBe(1);
    expect(sim.sent[0].raw).toContain("mlxread-debug.zip");
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(1);
  });

  test("no grant, invalid configuration, stale grants and occupied slots deny before delivery", async () => {
    for (const patch of [{ starts: Date.now() + 60000 }, { expires: 0 },
      { expires: Date.now() + 86400001 }, { spent: null }, { spent: ["a".repeat(32)] },
      { grant: "c".repeat(32) }]) {
      const sim = setup(patch);
      expect((await contact(sim.env)).status).toBe(503);
      expect(sim.sent).toHaveLength(0);
    }
    const sim = setup();
    for (const bad of [null, "", grant + ":0", grant + ":01", grant + ":31"]) {
      expect((await contact({ ...sim.env, MAIL_BUDGET: bad })).status).toBe(503);
    }
    sim.env.REPORTS.get = async () => null;
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(0);
  });

  test("unknown storage result never reaches the sender or restores a unit", async () => {
    const sim = setup();
    const put = sim.env.REPORTS.put;
    sim.env.REPORTS.put = async (...args) => {
      await put(...args);
      throw Error("lost write response");
    };
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(0);
    expect(sim.state().spent).toHaveLength(1);
    sim.env.REPORTS.put = put;
    expect((await contact(sim.env)).status).toBe(503);
  });

  test("validation precedes spending and unknown provider acceptance stays charged", async () => {
    const sim = setup();
    expect((await contact(sim.env, "bot")).status).toBe(200);
    expect(sim.state().spent).toHaveLength(0);
    sim.env.EMAIL.send = async () => { sim.sent.push(1); throw Error("lost response"); };
    expect((await contact(sim.env)).status).toBe(500);
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(1);
  });

  test("the deployed allowance must match the store, including across versions", async () => {
    const sim = setup();
    sim.env.MAIL_BUDGET = grant + ":2";
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(0);
    expect(sim.state().spent).toEqual([]);
  });

  test("two units survive write contention and a fresh handler sees the spent balance", async () => {
    const sim = setup({ limit: 2 });
    sim.env.MAIL_BUDGET = grant + ":2";
    const results = await Promise.all([contact(sim.env), contact(sim.env), contact(sim.env)]);
    expect(results.map(r => r.status).sort()).toEqual([200, 200, 503]);
    expect((await report({ ...sim.env })).status).toBe(503);
    expect(sim.sent).toHaveLength(2);
    expect(new Set(sim.state().spent).size).toBe(2);
  });

  test("a response without a new ETag is not a reservation", async () => {
    const sim = setup();
    sim.env.REPORTS.put = async () => ({ etag: 123 });
    expect((await contact(sim.env)).status).toBe(503);
    expect(sim.sent).toHaveLength(0);
  });
});
