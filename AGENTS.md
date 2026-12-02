# seatlock

A small ticket-booking HTTP service. It exists to demonstrate formal verification of a real codebase.

## Layout

- `src/booking.ts`: seat holds and the confirm flow. Holds expire; confirm charges the buyer and sells the seat.
- `src/store.ts`: async versioned store; `get` and `compareAndSet` are each atomic.
- `src/payments.ts`: payment gateway interface, an idempotent fake gateway, and the charge timeout.
- `src/server.ts`, `src/main.ts`: HTTP API on `node:http`.
- `src/access.ts`: who may refund a ticket.
- `src/split.ts`: split a group payment into per-person amounts in cents.

Node runs the TypeScript sources directly (type stripping), so there is no build step. Write source and tests without
comments.

## Verify

```sh
pnpm install
pnpm verify
```

`pnpm verify` runs the typecheck (`tsc`) and the test suite (`node --test`).
