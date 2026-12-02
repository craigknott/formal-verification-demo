import { BookingService, type Seat } from "../src/booking.ts";
import type { Clock } from "../src/clock.ts";
import type { PaymentGateway } from "../src/payments.ts";
import { MemoryStore } from "../src/store.ts";

export const holdTtlMs = 60_000;

export class ManualClock implements Clock {
  #now = 0;

  now(): number {
    return this.#now;
  }

  advance(ms: number): void {
    this.#now += ms;
  }
}

export function setup<G extends PaymentGateway>(gateway: G) {
  const store = new MemoryStore<Seat>();
  const clock = new ManualClock();
  const service = new BookingService({
    store,
    gateway,
    clock,
    holdTtlMs,
    priceCents: 4_500,
    chargeTimeoutMs: 1_000,
  });
  return { store, clock, gateway, service };
}

export async function heldBy(service: BookingService, seatId: string, buyer: string): Promise<string> {
  const result = await service.hold(seatId, buyer);
  if (!result.ok) {
    throw new Error(`expected ${buyer} to hold ${seatId}, got ${result.reason}`);
  }
  return result.holdId;
}
