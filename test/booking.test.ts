import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { FakeGateway } from "../src/payments.ts";
import { heldBy, holdTtlMs, setup } from "./support.ts";

describe("hold", () => {
  test("a buyer can hold an available seat", async () => {
    const { service } = setup(new FakeGateway());
    await service.addSeat("A1");

    const result = await service.hold("A1", "ana");

    assert.equal(result.ok, true);
    assert.equal((await service.seat("A1"))?.status, "held");
  });

  test("another buyer cannot hold a seat while the hold is valid", async () => {
    const { service } = setup(new FakeGateway());
    await service.addSeat("A1");
    await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.hold("A1", "ben"), { ok: false, reason: "unavailable" });
  });

  test("another buyer can take a seat after the hold expires", async () => {
    const { service, clock } = setup(new FakeGateway());
    await service.addSeat("A1");
    await heldBy(service, "A1", "ana");
    clock.advance(holdTtlMs);

    const result = await service.hold("A1", "ben");

    assert.equal(result.ok, true);
    assert.equal((await service.seat("A1"))?.status, "held");
  });

  test("an unknown seat cannot be held", async () => {
    const { service } = setup(new FakeGateway());

    assert.deepEqual(await service.hold("Z9", "ana"), { ok: false, reason: "unknown-seat" });
  });
});

describe("confirm", () => {
  test("confirming a valid hold charges once and sells the seat", async () => {
    const { service, gateway } = setup(new FakeGateway());
    await service.addSeat("A1");
    const holdId = await heldBy(service, "A1", "ana");

    const result = await service.confirm("A1", holdId, "ana");

    assert.deepEqual(result, { ok: true, ticket: { seatId: "A1", holdId, buyer: "ana" } });
    assert.deepEqual(await service.seat("A1"), { status: "sold", holdId, buyer: "ana" });
    assert.equal(gateway.charges().length, 1);
  });

  test("confirming again returns the same ticket without a second charge", async () => {
    const { service, gateway } = setup(new FakeGateway());
    await service.addSeat("A1");
    const holdId = await heldBy(service, "A1", "ana");
    await service.confirm("A1", holdId, "ana");

    const again = await service.confirm("A1", holdId, "ana");

    assert.deepEqual(again, { ok: true, ticket: { seatId: "A1", holdId, buyer: "ana" } });
    assert.equal(gateway.charges().length, 1);
  });

  test("a declined payment does not sell the seat", async () => {
    const { service, gateway } = setup(new FakeGateway({ decide: () => "declined" }));
    await service.addSeat("A1");
    const holdId = await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.confirm("A1", holdId, "ana"), {
      ok: false,
      reason: "payment-declined",
    });
    assert.notEqual((await service.seat("A1"))?.status, "sold");
    assert.equal(gateway.charges().length, 0);
  });

  test("an expired hold cannot be confirmed", async () => {
    const { service, clock, gateway } = setup(new FakeGateway());
    await service.addSeat("A1");
    const holdId = await heldBy(service, "A1", "ana");
    clock.advance(holdTtlMs);

    assert.deepEqual(await service.confirm("A1", holdId, "ana"), {
      ok: false,
      reason: "hold-expired",
    });
    assert.equal(gateway.charges().length, 0);
  });

  test("a buyer cannot confirm another buyer's hold", async () => {
    const { service, gateway } = setup(new FakeGateway());
    await service.addSeat("A1");
    const holdId = await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.confirm("A1", holdId, "ben"), { ok: false, reason: "no-hold" });
    assert.equal(gateway.charges().length, 0);
  });
});
