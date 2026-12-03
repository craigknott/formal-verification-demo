import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { BookingService, type Seat } from "../src/booking.ts";
import { FakeGateway, GatewayTimeoutError } from "../src/payments.ts";
import {
  after,
  heldBy,
  holdTtlMs,
  ManualGateway,
  ScriptedGateway,
  setup,
  SparseVersionStore,
} from "./support.ts";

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

  test("L3: a charge whose answer is lost to a timeout still sells the seat after the hold expires", async () => {
    const { service, clock, gateway } = setup(new ManualGateway(), { chargeTimeoutMs: 5 });
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const first = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    gateway.decide(anaHold, "charged");
    clock.advance(holdTtlMs);
    const benHold = await service.hold("A1", "ben");
    const seatWhileAnswerIsLost = await service.seat("A1");
    const firstResult = await first;
    const retry = await service.confirm("A1", anaHold, "ana");

    const ticket = { ok: true, ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" } };
    assert.deepEqual(seatWhileAnswerIsLost, { status: "paying", holdId: anaHold, buyer: "ana" });
    assert.deepEqual(benHold, { ok: false, reason: "unavailable" });
    assert.deepEqual(firstResult, ticket);
    assert.deepEqual(retry, ticket);
    assert.deepEqual(await service.seat("A1"), { status: "sold", holdId: anaHold, buyer: "ana" });
    assert.equal(gateway.charges().length, 1);
  });

  test("L3: a retry after the hold expires joins the payment in progress", async () => {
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

describe("findings from the independent review", () => {
  test("L2, L3: a gateway that always answers after the timeout still completes the confirm", { timeout: 2_000 }, async () => {
    const gateway = new FakeGateway({ latencyMs: 30 });
    const { service } = setup(gateway, { chargeTimeoutMs: 5 });
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.confirm("A1", anaHold, "ana"), {
      ok: true,
      ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" },
    });
    assert.equal(gateway.charges().length, 1);
  });

  test("L3: confirm settles with the version the store returns, not a guessed one", async () => {
    const { service, gateway } = setup(new ManualGateway(), { store: new SparseVersionStore<Seat>() });
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    const confirm = service.confirm("A1", anaHold, "ana");
    await gateway.received(anaHold);
    gateway.answer(anaHold, "charged");

    assert.deepEqual(await confirm, {
      ok: true,
      ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" },
    });
    assert.deepEqual(await service.seat("A1"), { status: "sold", holdId: anaHold, buyer: "ana" });
  });

  test("L2, L3: a gateway call that throws or fails at once does not stop the retry", { timeout: 2_000 }, async () => {
    const gateway = new ScriptedGateway([
      () => {
        throw new GatewayTimeoutError(5);
      },
      () => Promise.reject(new GatewayTimeoutError(5)),
      () => Promise.resolve("charged"),
    ]);
    const { service } = setup(gateway, { chargeTimeoutMs: 5 });
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.confirm("A1", anaHold, "ana"), {
      ok: true,
      ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" },
    });
    assert.equal(gateway.requests().length, 3);
  });

  test("L2, L3: a late error from an earlier attempt does not abort a later attempt that succeeds", { timeout: 2_000 }, async () => {
    const gateway = new ScriptedGateway([
      () =>
        after(20, () => {
          throw new Error("connection reset");
        }),
      () => after(30, () => "charged" as const),
    ]);
    const { service } = setup(gateway, { chargeTimeoutMs: 5 });
    await service.addSeat("A1");
    const anaHold = await heldBy(service, "A1", "ana");

    assert.deepEqual(await service.confirm("A1", anaHold, "ana"), {
      ok: true,
      ticket: { seatId: "A1", holdId: anaHold, buyer: "ana" },
    });
    assert.deepEqual(await service.seat("A1"), { status: "sold", holdId: anaHold, buyer: "ana" });
  });
});
