# Formal verification of seatlock

This folder holds machine-checked models of the parts of `seatlock` where bugs hide in interleavings, rare states, or
unbounded inputs. `sh formal/verify.sh` runs every check listed in `formal/checks`, and `pnpm verify` runs it after
the typecheck and the tests.

| Model | Tool | Code | Question |
| --- | --- | --- | --- |
| `tla/Booking.tla` | TLA+ with TLC 2.19 (tla2tools 1.7.4) | `src/booking.ts`, `src/payments.ts`, `src/store.ts` | Can an interleaving of holds, confirms, expiry, retries, gateway delays, or a crash lose a buyer's money or sell a seat twice? |
| `alloy/Access.als` | Alloy 6.2.0 | `src/access.ts` | Can any shape of memberships, roles, events, and tickets let the wrong person refund a ticket? |
| `lean/Split.lean` | Lean 4.36.0, core only | `src/split.ts` | Does the payment split add up and stay fair for every input? |

TLC and Alloy explore every state within the bounds below, so their results read "no violation within the bounds".
Only the Lean theorems are proofs.

## Confirmed properties

The user confirmed these properties, assumptions, and bounds on 2026-12-02, before any model existed. They are
fixed. Change one only when the user agrees.

### Booking flow (TLA+)

| ID | Kind | Property | Checked as |
| --- | --- | --- | --- |
| S1 | Safety | A seat is never sold to two buyers. | `NoDoubleSale` |
| S2 | Safety | A buyer is never charged twice for one hold, even when the client retries after a timeout. | `ChargedOnce` |
| S3 | Safety | A payment is accepted only for a buyer whose hold is on the seat, and from then on the seat stays with that hold. | `PaymentKeepsSeat` |
| L1 | Liveness | Every successful charge eventually ends as a ticket or a refund. | Implied by L3 |
| L2 | Liveness | Every confirm eventually returns a ticket or a rejection. | `ConfirmReturns` |
| L3 | Liveness | Every accepted payment is eventually fulfilled: the seat is sold to that buyer, even across a server crash. | `ChargeFulfilled` |

S3 and L3 come from the user's answer about crashes: "if payment accepted the booking must have been held first and
then fulfilled". L3 does not accept a refund, so it is stronger than L1. The model checks L3, and L1 follows from it.
With crashes in scope, L2 means: every confirm that the server is handling returns, or a crash kills it. After a
crash, the client sees a connection error and may retry.

Environment assumptions:

- Buyers act concurrently. Each store call (`get`, `compareAndSet`) is one atomic step. The code between two
  `await`s is one step, so a read and the write that depends on it are two steps.
- A hold can expire between any two steps. There is one server clock, with no skew.
- The gateway decides each idempotency key once and returns the same outcome for every later request with that key.
  It can be slow. A charge request that was already sent can still be processed after the handler gave up or the
  server crashed.
- The client can retry confirm at any time, including while its first request is still running.
- The server can crash at any step. A crash kills every in-flight request. The store and the gateway survive it.
- Fairness: the server keeps running every live request, and the gateway eventually processes every request it
  receives. Clients, expiry, and crashes have no fairness: they may act or stay idle forever.

Bounds: 2 buyers, 1 seat, at most 2 holds per buyer, at most 2 confirm requests per buyer (one original and one
retry), and at most 1 crash.

Out of scope: more than one seat or one server instance, store failures, gateway errors other than timeouts, the HTTP
layer, prices, and buyer authentication.

### Refund permissions (Alloy)

| ID | Kind | Property | Checked as |
| --- | --- | --- | --- |
| A1 | Safety | Staff never refund a ticket for another org's event: anyone other than the ticket's holder who can refund it has an active membership in the event's host org. | `StaffStayInTheirOrg` |
| A2 | Safety | A buyer can refund only their own ticket, and only before the event starts: anyone without an active membership in the host org who can refund a ticket is its current holder, and the event has not started. | `BuyersRefundOnlyOwnUnstartedTickets` |

Scope: up to 3 atoms of each signature.

### Group payment split (Lean)

| ID | Property | Checked as |
| --- | --- | --- |
| P1 | For every total and every positive number of parts, the parts add up to exactly the total, and there are as many parts as requested. | `splitCents_sum`, `splitCents_length` |
| P2 | Any two parts differ by at most one cent. | `splitCents_fair` |

## Model-to-code map

Commit `710a7c7` (the naive confirm flow). Each model action is one atomic step of the code.

| Model | Code |
| --- | --- |
| `StartHold(b)`, `StartConfirm(b)` | A client sends `POST /seats/:id/holds` or `POST /seats/:id/holds/:holdId/confirm`. A client may confirm again at any time, which covers a retry after a timeout. |
| `HoldRead(b)` | `src/booking.ts:75`: `store.get` in `hold`. |
| `HoldWrite(b)` | `src/booking.ts:79-91`: the clock check in `isFree` (`src/booking.ts:127`), then `compareAndSet`. |
| `ConfirmRead(s)` | `src/booking.ts:96`: `store.get` in `confirm`. |
| `ConfirmCheck(s)` | `src/booking.ts:98-115`: the sold, owner, and expiry checks, then sending the charge. |
| `ConfirmReceive(s)` | `src/booking.ts:112-118`: the gateway answer arrives. |
| `ConfirmTimeout(s)` | `src/payments.ts:58-69`: `withTimeout` throws `GatewayTimeoutError`, and the server answers 504. |
| `ConfirmWrite(s)` | `src/booking.ts:119-124`: `compareAndSet` to `sold` with the version read in `ConfirmRead`. |
| `Gateway(h)` | `src/payments.ts:36-48`: the gateway decides an idempotency key once. The key is the hold id. |
| `Expire` | The clock passes the hold's `expiresAt`. |
| `Crash` | The process dies. `MemoryStore` stands in for a database that survives. |
| `fresh` in `hread` and `rd` | `src/store.ts:19-26`. `compareAndSet` succeeds exactly when no write happened since the read, because versions only increase. The model keeps that fact instead of the version number. |

## Results

### At commit `710a7c7` (naive confirm)

| Property | Result |
| --- | --- |
| S3 `PaymentKeepsSeat` | **Violated.** Ana holds the seat. Her confirm checks the hold and sends the charge. The hold expires while the gateway works, and Ben's hold request, which read the seat a moment earlier, takes the seat. The gateway then charges Ana. Her `compareAndSet` fails, and she gets `conflict`: she paid and has no seat. `test/regressions.test.ts` replays this on the real code and fails. |
| L3 `ChargeFulfilled` | **Violated.** Ana's charge goes through, but the answer is slow. Her client retries, and the first request times out with a 504. The hold expires, the retry is rejected with `hold-expired`, and Ben takes the seat. Nothing will ever give Ana the seat or her money back. |
| S1 `NoDoubleSale`, S2 `ChargedOnce` | No violation within the bounds (2,602,249 distinct states, 11 s). The final `compareAndSet` prevents a double sale, and the hold id as idempotency key prevents a double charge. |
| L2 `ConfirmReturns` | No violation within the bounds (342 s). |
| A1, A2 | No counterexample within scope 3. |
| P1, P2 | Proved. |

## Witnesses

Each witness is an invariant that says a goal is never reached. TLC must violate it, which shows that the model
reaches the states the properties are about.

| Witness | Goal it reaches |
| --- | --- |
| `BookingWitnessTicket.cfg` (`NoTicketIssued`) | A buyer receives a ticket. |
| `BookingWitnessTakeover.cfg` (`NoTakeover`) | A buyer takes a seat after another buyer's hold expires. |
| `BookingWitnessRetry.cfg` (`NoConcurrentCharge`) | A buyer's original confirm and its retry wait on the same charge at once. |
| `Access.als` runs | Staff refund another buyer's ticket; a holder refunds a ticket someone else bought; a host-org member cannot refund. |
| `Split.lean` example | `splitCents 1000 3 = [334, 333, 333]`, with `0 < 3`, so the hypothesis of `splitCents_sum` can hold. |
