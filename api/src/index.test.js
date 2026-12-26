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
