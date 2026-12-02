import assert from "node:assert/strict";
import { test } from "node:test";
import fc from "fast-check";
import { BookingService, type ConfirmResult, type Seat } from "../src/booking.ts";
import type { ChargeOutcome, ChargeRequest, PaymentGateway } from "../src/payments.ts";
import { MemoryStore, type Store } from "../src/store.ts";
import { holdTtlMs, ManualClock } from "./support.ts";

const plan = fc.record({
  buyers: fc.array(fc.constantFrom("ana", "ben"), { minLength: 1, maxLength: 3 }),
  retries: fc.array(fc.boolean(), { minLength: 3, maxLength: 3 }),
  declines: fc.array(fc.boolean(), { minLength: 3, maxLength: 3 }),
});

test("random interleavings keep S1, S2, and S3", async () => {
  await fc.assert(
    fc.asyncProperty(fc.scheduler(), plan, async (scheduler, { buyers, retries, declines }) => {
      const memory = new MemoryStore<Seat>();
      const later = async <T>(operation: () => Promise<T>): Promise<T> => {
        await scheduler.schedule(Promise.resolve("request"));
        const result = await operation();
        await scheduler.schedule(Promise.resolve("response"));
        return result;
      };
      const store: Store<Seat> = {
        get: (key) => later(() => memory.get(key)),
        compareAndSet: (key, version, value) => later(() => memory.compareAndSet(key, version, value)),
        entries: () => memory.entries(),
      };
      const outcomes = new Map<string, ChargeOutcome>();
      const charges: ChargeRequest[] = [];
      const gateway: PaymentGateway = {
        charge: (request) =>
          later(async () => {
            let outcome = outcomes.get(request.idempotencyKey);
            if (outcome === undefined) {
              outcome = declines[outcomes.size] === true ? "declined" : "charged";
              outcomes.set(request.idempotencyKey, outcome);
              if (outcome === "charged") {
                charges.push(request);
              }
            }
            return outcome;
          }),
      };
      const clock = new ManualClock();
      const service = new BookingService({
        store,
        gateway,
        clock,
        holdTtlMs,
        priceCents: 4_500,
        chargeTimeoutMs: 60_000,
      });
      await memory.compareAndSet("A1", 0, { status: "available" });

      const tickets: string[] = [];
      const record = (result: ConfirmResult) => {
        if (result.ok) {
          tickets.push(result.ticket.buyer);
        }
      };
      const expiry = scheduler.schedule(Promise.resolve("expire")).then(() => clock.advance(holdTtlMs));
      const runs = buyers.map(async (buyer, index) => {
        const held = await service.hold("A1", buyer);
        if (!held.ok) {
          return;
        }
        const attempts = [service.confirm("A1", held.holdId, buyer)];
        if (retries[index] === true) {
          attempts.push(service.confirm("A1", held.holdId, buyer));
        }
        for (const result of await Promise.all(attempts)) {
          record(result);
        }
      });
      await scheduler.waitFor(Promise.all([...runs, expiry]));

      const seat = (await memory.get("A1"))?.value;
      assert.ok(new Set(tickets).size <= 1, `S1: tickets for ${[...new Set(tickets)].join(", ")}`);
      assert.ok(
        charges.length <= 1,
        `S2/S3: one seat but accepted charges for ${charges.map((charge) => charge.buyer).join(", ")}`,
      );
      for (const charge of charges) {
        assert.deepEqual(
          seat,
          { status: "sold", holdId: charge.idempotencyKey, buyer: charge.buyer },
          `S3: ${charge.buyer} paid but the seat is ${JSON.stringify(seat)}`,
        );
      }
      if (charges.length === 0) {
        assert.equal(tickets.length, 0);
      }
    }),
    { numRuns: 1_000 },
  );
});
