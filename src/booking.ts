import { randomUUID } from "node:crypto";
import type { Clock } from "./clock.ts";
import { withTimeout, type PaymentGateway } from "./payments.ts";
import type { Store } from "./store.ts";

export type Seat =
  | { readonly status: "available" }
  | {
      readonly status: "held";
      readonly holdId: string;
      readonly buyer: string;
      readonly expiresAt: number;
    }
  | { readonly status: "sold"; readonly holdId: string; readonly buyer: string };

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
    return this.#store.compareAndSet(seatId, 0, { status: "available" });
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
    if (!(await this.#store.compareAndSet(seatId, read.version, held))) {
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
    if (seat.status !== "held" || seat.holdId !== holdId || seat.buyer !== buyer) {
      return { ok: false, reason: "no-hold" };
    }
    if (this.#clock.now() >= seat.expiresAt) {
      return { ok: false, reason: "hold-expired" };
    }
    const outcome = await withTimeout(
      this.#gateway.charge({ idempotencyKey: holdId, buyer, amountCents: this.#priceCents }),
      this.#chargeTimeoutMs,
    );
    if (outcome === "declined") {
      return { ok: false, reason: "payment-declined" };
    }
    const sold: Seat = { status: "sold", holdId, buyer };
    if (!(await this.#store.compareAndSet(seatId, read.version, sold))) {
      return { ok: false, reason: "conflict" };
    }
    return { ok: true, ticket: { seatId, holdId, buyer } };
  }
}

function isFree(seat: Seat, now: number): boolean {
  return seat.status === "available" || (seat.status === "held" && now >= seat.expiresAt);
}
