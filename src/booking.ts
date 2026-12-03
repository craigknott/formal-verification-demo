import { randomUUID } from "node:crypto";
import type { Clock } from "./clock.ts";
import {
  GatewayTimeoutError,
  withTimeout,
  type ChargeOutcome,
  type PaymentGateway,
} from "./payments.ts";
import type { Store } from "./store.ts";

export type Seat =
  | { readonly status: "available" }
  | {
      readonly status: "held";
      readonly holdId: string;
      readonly buyer: string;
      readonly expiresAt: number;
    }
  | { readonly status: "paying"; readonly holdId: string; readonly buyer: string }
  | { readonly status: "sold"; readonly holdId: string; readonly buyer: string };

type PayingSeat = Extract<Seat, { status: "paying" }>;

export type Ticket = {
  readonly seatId: string;
  readonly holdId: string;
  readonly buyer: string;
};

export type HoldRejection = "unknown-seat" | "unavailable" | "conflict";

export type ConfirmRejection =
  | "unknown-seat"
  | "sold"
  | "no-hold"
  | "hold-expired"
  | "payment-declined"
  | "conflict";

export type HoldResult =
  | { readonly ok: true; readonly holdId: string; readonly expiresAt: number }
  | { readonly ok: false; readonly reason: HoldRejection };

export type ConfirmResult =
  | { readonly ok: true; readonly ticket: Ticket }
  | { readonly ok: false; readonly reason: ConfirmRejection };

export type BookingOptions = {
  readonly store: Store<Seat>;
  readonly gateway: PaymentGateway;
  readonly clock: Clock;
  readonly holdTtlMs: number;
  readonly priceCents: number;
  readonly chargeTimeoutMs: number;
};

export class BookingService {
  readonly #store: Store<Seat>;
  readonly #gateway: PaymentGateway;
  readonly #clock: Clock;
  readonly #holdTtlMs: number;
  readonly #priceCents: number;
  readonly #chargeTimeoutMs: number;

  constructor(options: BookingOptions) {
    this.#store = options.store;
    this.#gateway = options.gateway;
    this.#clock = options.clock;
    this.#holdTtlMs = options.holdTtlMs;
    this.#priceCents = options.priceCents;
    this.#chargeTimeoutMs = options.chargeTimeoutMs;
  }

  async addSeat(seatId: string): Promise<boolean> {
    return (await this.#store.compareAndSet(seatId, 0, { status: "available" })) !== undefined;
  }

  async seat(seatId: string): Promise<Seat | undefined> {
    return (await this.#store.get(seatId))?.value;
  }

  async hold(seatId: string, buyer: string): Promise<HoldResult> {
    const read = await this.#store.get(seatId);
    if (read === undefined) {
      return { ok: false, reason: "unknown-seat" };
    }
    const now = this.#clock.now();
    if (!isFree(read.value, now)) {
      return { ok: false, reason: "unavailable" };
    }
    const held: Seat = {
      status: "held",
      holdId: randomUUID(),
      buyer,
      expiresAt: now + this.#holdTtlMs,
    };
    if ((await this.#store.compareAndSet(seatId, read.version, held)) === undefined) {
      return { ok: false, reason: "conflict" };
    }
    return { ok: true, holdId: held.holdId, expiresAt: held.expiresAt };
  }

  async confirm(seatId: string, holdId: string, buyer: string): Promise<ConfirmResult> {
    const read = await this.#store.get(seatId);
    if (read === undefined) {
      return { ok: false, reason: "unknown-seat" };
    }
    const seat = read.value;
    if (seat.status === "sold") {
      return seat.holdId === holdId && seat.buyer === buyer
        ? { ok: true, ticket: { seatId, holdId, buyer } }
        : { ok: false, reason: "sold" };
    }
    if (seat.status === "paying" && seat.holdId === holdId && seat.buyer === buyer) {
      return this.#settle(seatId, read.version, seat);
    }
    if (seat.status !== "held" || seat.holdId !== holdId || seat.buyer !== buyer) {
      return { ok: false, reason: "no-hold" };
    }
    if (this.#clock.now() >= seat.expiresAt) {
      return { ok: false, reason: "hold-expired" };
    }
    const paying: PayingSeat = { status: "paying", holdId, buyer };
    const payingVersion = await this.#store.compareAndSet(seatId, read.version, paying);
    if (payingVersion === undefined) {
      return { ok: false, reason: "conflict" };
    }
    return this.#settle(seatId, payingVersion, paying);
  }

  async recover(): Promise<number> {
    let settled = 0;
    for (const [seatId, { value, version }] of await this.#store.entries()) {
      if (value.status === "paying") {
        await this.#settle(seatId, version, value);
        settled += 1;
      }
    }
    return settled;
  }

  async #settle(seatId: string, version: number, paying: PayingSeat): Promise<ConfirmResult> {
    const { holdId, buyer } = paying;
    const outcome = await this.#chargeUntilAnswered(holdId, buyer);
    const next: Seat =
      outcome === "charged" ? { status: "sold", holdId, buyer } : { status: "available" };
    if ((await this.#store.compareAndSet(seatId, version, next)) !== undefined) {
      return outcome === "charged"
        ? { ok: true, ticket: { seatId, holdId, buyer } }
        : { ok: false, reason: "payment-declined" };
    }
    const after = (await this.#store.get(seatId))?.value;
    if (after?.status === "sold" && after.holdId === holdId) {
      return { ok: true, ticket: { seatId, holdId, buyer } };
    }
    return { ok: false, reason: outcome === "charged" ? "conflict" : "payment-declined" };
  }

  async #chargeUntilAnswered(holdId: string, buyer: string): Promise<ChargeOutcome> {
    const request = { idempotencyKey: holdId, buyer, amountCents: this.#priceCents };
    const answer = Promise.withResolvers<ChargeOutcome>();
    for (;;) {
      new Promise<ChargeOutcome>((attempt) => attempt(this.#gateway.charge(request))).then(
        answer.resolve,
        () => undefined,
      );
      try {
        return await withTimeout(answer.promise, this.#chargeTimeoutMs);
      } catch (error) {
        if (!(error instanceof GatewayTimeoutError)) {
          throw error;
        }
      }
    }
  }
}

function isFree(seat: Seat, now: number): boolean {
  return seat.status === "available" || (seat.status === "held" && now >= seat.expiresAt);
}
