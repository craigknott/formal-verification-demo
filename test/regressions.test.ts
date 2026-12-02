import assert from "node:assert/strict";
import { describe, test } from "node:test";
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
});
