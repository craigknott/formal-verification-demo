import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { BookingService } from "../src/booking.ts";
import { heldBy, holdTtlMs, ManualGateway, setup } from "./support.ts";

describe("counterexamples found by the TLA+ model", () => {
  test("S3: a payment accepted after the hold expires still gets the seat", async () => {
    const { service, clock, gateway } = setup(new ManualGateway());
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const anaConfirm = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    clock.advance(holdTtlMs);
    const benHold = await service.hold("A1", "ben");
    gateway.answer(anaHold, "charged");

    assert.deepEqual(gateway.charges().map((charge) => charge.buyer), ["ana"]);
    assert.deepEqual(await anaConfirm, {
      ok: true,
      ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" },
    });
    assert.deepEqual(benHold, { ok: false, reason: "unavailable" });
    assert.deepEqual(await service.seat("A1"), { status: "sold", holdId: anaHold, buyer: "ana" });
  });

  test("L3: a retry after the hold expires still completes an accepted payment", async () => {
    const { service, clock, gateway } = setup(new ManualGateway());
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const first = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    clock.advance(holdTtlMs);
    const retry = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold, 2);
    const benHold = await service.hold("A1", "ben");
    gateway.answer(anaHold, "charged");

    const ticket = { ok: true, ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" } };
    assert.deepEqual(await first, ticket);
    assert.deepEqual(await retry, ticket);
    assert.deepEqual(benHold, { ok: false, reason: "unavailable" });
    assert.equal(gateway.charges().length, 1);
  });

  test("L3: after a crash mid-payment, recovery completes the sale", async () => {
    const { service, store, clock, gateway } = setup(new ManualGateway());
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    void service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    gateway.decide(anaHold, "charged");
    clock.advance(holdTtlMs);
    const restarted = new BookingService({
      store,
      gateway,
      clock,
      holdTtlMs,
      priceCents: 4_500,
      chargeTimeoutMs: 1_000,
    });

    assert.equal(await restarted.recover(), 1);
    assert.deepEqual(await restarted.seat("A1"), { status: "sold", holdId: anaHold, buyer: "ana" });
    assert.deepEqual(await restarted.hold("A1", "ben"), { ok: false, reason: "unavailable" });
    assert.equal(gateway.charges().length, 1);
  });

  test("S2: a retry while the first confirm is paying gets the ticket and charges once", async () => {
    const { service, gateway } = setup(new ManualGateway());
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const first = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    const retry = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold, 2);
    gateway.answer(anaHold, "charged");

    assert.equal((await first).ok, true);
    assert.equal((await retry).ok, true);
    assert.equal(gateway.charges().length, 1);
  });

  test("a declined payment releases the seat", async () => {
    const { service, gateway } = setup(new ManualGateway());
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const confirm = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    gateway.answer(anaHold, "declined");

    assert.deepEqual(await confirm, { ok: false, reason: "payment-declined" });
    assert.deepEqual(await service.seat("A1"), { status: "available" });
    assert.equal((await service.hold("A1", "ben")).ok, true);
  });
});
