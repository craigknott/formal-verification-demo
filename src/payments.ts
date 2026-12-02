export type ChargeOutcome = "charged" | "declined";

export type ChargeRequest = {
  readonly idempotencyKey: string;
  readonly buyer: string;
  readonly amountCents: number;
};

export interface PaymentGateway {
  charge(request: ChargeRequest): Promise<ChargeOutcome>;
}

export class GatewayTimeoutError extends Error {
  constructor(timeoutMs: number) {
    super(`payment gateway did not answer within ${timeoutMs} ms`);
    this.name = "GatewayTimeoutError";
  }
}

export type FakeGatewayOptions = {
  readonly latencyMs?: number;
  readonly decide?: (request: ChargeRequest) => ChargeOutcome;
};

export class FakeGateway implements PaymentGateway {
  readonly #outcomes = new Map<string, ChargeOutcome>();
  readonly #charges: ChargeRequest[] = [];
  readonly #latencyMs: number;
  readonly #decide: (request: ChargeRequest) => ChargeOutcome;

  constructor(options: FakeGatewayOptions = {}) {
    this.#latencyMs = options.latencyMs ?? 0;
    this.#decide = options.decide ?? (() => "charged");
  }

  async charge(request: ChargeRequest): Promise<ChargeOutcome> {
    await new Promise((resolve) => setTimeout(resolve, this.#latencyMs));
    const known = this.#outcomes.get(request.idempotencyKey);
    if (known !== undefined) {
      return known;
    }
    const outcome = this.#decide(request);
    this.#outcomes.set(request.idempotencyKey, outcome);
    if (outcome === "charged") {
      this.#charges.push(request);
    }
    return outcome;
  }

  charges(): readonly ChargeRequest[] {
    return [...this.#charges];
  }
}

export async function withTimeout<T>(work: Promise<T>, timeoutMs: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new GatewayTimeoutError(timeoutMs)), timeoutMs);
  });
  try {
    return await Promise.race([work, timeout]);
  } finally {
    clearTimeout(timer);
  }
}
