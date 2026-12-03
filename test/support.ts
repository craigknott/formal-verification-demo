import { BookingService, type Seat } from "../src/booking.ts";
import type { Clock } from "../src/clock.ts";
import type { ChargeOutcome, ChargeRequest, PaymentGateway } from "../src/payments.ts";
import { MemoryStore, type Store, type Versioned } from "../src/store.ts";

export const holdTtlMs = 60_000;

export class SparseVersionStore<T> implements Store<T> {
  readonly #records = new Map<string, Versioned<T>>();

  async get(key: string): Promise<Versioned<T> | undefined> {
    return this.#records.get(key);
  }

  async compareAndSet(key: string, expectedVersion: number, value: T): Promise<number | undefined> {
    const currentVersion = this.#records.get(key)?.version ?? 0;
    if (currentVersion !== expectedVersion) {
      return undefined;
    }
    const version = currentVersion + 2;
    this.#records.set(key, { value, version });
    return version;
  }

  async entries(): Promise<ReadonlyArray<readonly [string, Versioned<T>]>> {
    return [...this.#records];
  }
}

export class ManualClock implements Clock {
  #now = 0;

  now(): number {
    return this.#now;
  }

  advance(ms: number): void {
    this.#now += ms;
  }
}

export type SetupOptions = {
  readonly store?: Store<Seat>;
  readonly chargeTimeoutMs?: number;
};

export function setup<G extends PaymentGateway>(gateway: G, options: SetupOptions = {}) {
  const store = options.store ?? new MemoryStore<Seat>();
  const clock = new ManualClock();
  const service = new BookingService({
    store,
    gateway,
    clock,
    holdTtlMs,
    priceCents: 4_500,
    chargeTimeoutMs: options.chargeTimeoutMs ?? 1_000,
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
    const deadline = Date.now() + 1_000;
    while (this.#waitingFor(idempotencyKey).length < calls) {
      if (Date.now() > deadline) {
        throw new Error(`gateway never received ${calls} call(s) for ${idempotencyKey}`);
      }
      await new Promise((resolve) => setImmediate(resolve));
    }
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

export type ScriptStep = () => Promise<ChargeOutcome>;

export function after<T>(ms: number, work: () => T): Promise<T> {
  return new Promise((resolve) => setTimeout(resolve, ms)).then(work);
}

export class ScriptedGateway implements PaymentGateway {
  readonly #steps: readonly ScriptStep[];
  readonly #requests: ChargeRequest[] = [];

  constructor(steps: readonly ScriptStep[]) {
    this.#steps = steps;
  }

  charge(request: ChargeRequest): Promise<ChargeOutcome> {
    const step = this.#steps[this.#requests.length] ?? (() => new Promise<ChargeOutcome>(() => undefined));
    this.#requests.push(request);
    return step();
  }

  requests(): readonly ChargeRequest[] {
    return [...this.#requests];
  }
}
