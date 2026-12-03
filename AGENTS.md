# seatlock

A small ticket-booking HTTP service. It exists to demonstrate formal verification of a real codebase.

## Layout

- `src/booking.ts`: seat holds and the confirm flow. Holds expire; confirm charges the buyer and sells the seat.
- `src/store.ts`: async versioned store; `get` and `compareAndSet` are each atomic, and `compareAndSet` returns the
  new version.
- `src/payments.ts`: payment gateway interface, an idempotent fake gateway, and the gateway timeout error.
- `src/server.ts`, `src/main.ts`: HTTP API on `node:http`.
- `src/access.ts`: who may refund a ticket.
- `src/split.ts`: split a group payment into per-person amounts in cents.
- `formal/`: TLA+, Alloy, and Lean models of the code above. `formal/README.md` lists the confirmed properties and
  maps each model action to the code it represents. When you change mapped code, update the model in the same change.
- `docs/images/`: SVG diagrams for `README.md`. They show the architecture, the confirm flow, and the TLC traces, so
  update them when those change.

Node runs the TypeScript sources directly (type stripping), so there is no build step. Write source and tests without
comments.

## Verify

```sh
pnpm install
pnpm verify
```

`pnpm verify` runs the typecheck (`tsc`), the test suite (`node --test`), and the formal checks
(`sh formal/verify.sh`). The formal checks need Java 17 or newer on `PATH` and elan for Lean
(`curl https://elan.lean-lang.org/elan-init.sh -sSf | sh`). The TLA+ and Alloy jars download on first use and are
checksum-pinned. Run one formal check with `sh formal/verify.sh <path-filter>`.
