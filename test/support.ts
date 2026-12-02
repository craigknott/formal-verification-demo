import { BookingService, type Seat } from "../src/booking.ts";
import type { Clock } from "../src/clock.ts";
import type { ChargeOutcome, ChargeRequest, PaymentGateway } from "../src/payments.ts";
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

type WaitingCall = {
  readonly request: ChargeRequest;
  readonly answer: (outcome: ChargeOutcome) => void;
};

export class ManualGateway implements PaymentGateway {
  readonly #outcomes = new Map<string, ChargeOutcome>();
  readonly #charges: ChargeRequest[] = [];
  #waiting: WaitingCall[] = [];

  charge(request: ChargeRequest): Promise<ChargeOutcome> {
    const known = this.#outcomes.get(request.idempotencyKey);
    if (known !== undefined) {
      return Promise.resolve(known);
    }
    return new Promise((answer) => this.#waiting.push({ request, answer }));
  }

  async received(idempotencyKey: string, calls = 1): Promise<void> {
    for (let turn = 0; turn < 1_000; turn += 1) {
      if (this.#waitingFor(idempotencyKey).length >= calls) {
        return;
      }
      await new Promise((resolve) => setImmediate(resolve));
    }
    throw new Error(`gateway never received ${calls} call(s) for ${idempotencyKey}`);
  }

  decide(idempotencyKey: string, outcome: ChargeOutcome): ChargeOutcome {
    const known = this.#outcomes.get(idempotencyKey);
    if (known !== undefined) {
      return known;
    }
    const [first] = this.#waitingFor(idempotencyKey);
    if (first === undefined) {
      throw new Error(`no charge request for ${idempotencyKey}`);
    }
    this.#outcomes.set(idempotencyKey, outcome);
    if (outcome === "charged") {
      this.#charges.push(first.request);
    }
    return outcome;
  }

  answer(idempotencyKey: string, outcome: ChargeOutcome): void {
    const decided = this.decide(idempotencyKey, outcome);
    const answered = this.#waitingFor(idempotencyKey);
    this.#waiting = this.#waiting.filter((call) => !answered.includes(call));
    for (const call of answered) {
      call.answer(decided);
    }
  }

  charges(): readonly ChargeRequest[] {
    return [...this.#charges];
  }

  #waitingFor(idempotencyKey: string): WaitingCall[] {
    return this.#waiting.filter((call) => call.request.idempotencyKey === idempotencyKey);
  }
}
