import assert from "node:assert/strict";
import type { AddressInfo } from "node:net";
import { after, before, describe, test } from "node:test";
import { FakeGateway } from "../src/payments.ts";
import { createBookingServer } from "../src/server.ts";
import { setup } from "./support.ts";

describe("HTTP API", () => {
  const { service } = setup(new FakeGateway());
  const server = createBookingServer(service);
  let base = "";

  before(async () => {
    await service.addSeat("A1");
    await new Promise<void>((resolve) => server.listen(0, resolve));
    base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  });

  after(() => {
    server.close();
  });

  const post = (path: string, body: unknown) =>
    fetch(`${base}${path}`, { method: "POST", body: JSON.stringify(body) });

  test("hold, confirm, and read back a sold seat", async () => {
    const hold = await post("/seats/A1/holds", { buyer: "ana" });
    assert.equal(hold.status, 201);
    const { holdId } = (await hold.json()) as { holdId: string };

    const blocked = await post("/seats/A1/holds", { buyer: "ben" });
    assert.equal(blocked.status, 409);

    const confirm = await post(`/seats/A1/holds/${holdId}/confirm`, { buyer: "ana" });
    assert.equal(confirm.status, 200);
    assert.deepEqual(await confirm.json(), { seatId: "A1", holdId, buyer: "ana" });

    const seat = await fetch(`${base}/seats/A1`);
    assert.deepEqual(await seat.json(), { status: "sold" });
  });

  test("the public seat view does not reveal the hold id or the buyer", async () => {
    await service.addSeat("B1");
    await post("/seats/B1/holds", { buyer: "ana" });

    const body = (await (await fetch(`${base}/seats/B1`)).json()) as Record<string, unknown>;

    assert.deepEqual(Object.keys(body).sort(), ["expiresAt", "status"]);
    assert.equal(body["status"], "held");
  });

  test("rejects a request without a buyer", async () => {
    assert.equal((await post("/seats/A1/holds", {})).status, 400);
  });

  test("returns 404 for unknown seats and routes", async () => {
    assert.equal((await post("/seats/Z9/holds", { buyer: "ana" })).status, 404);
    assert.equal((await fetch(`${base}/nope`)).status, 404);
  });
});
