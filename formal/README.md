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

How L2 and L3 are written in the model. The direct form, "each busy confirm leads to done" and "each accepted
charge leads to a sale", is one leads-to formula per confirm slot or per hold: 8 tableau branches. On the fixed model
that check had not finished one pass after 3 minutes. The model checks an equivalent form with one branch each:

- `ConfirmReturns` is "infinitely often, no confirm is busy". It equals the direct form because each confirm slot
  runs at most once: it never returns to idle, and once done or dead it stays so (`SlotsRunOnce`).
- `ChargeFulfilled` is "infinitely often, every accepted charge is a sale". It equals the direct form because an
  accepted charge never reverts (`ChargesAreFinal`) and a sale never changes (`SalesAreFinal`).

TLC checks `SlotsRunOnce`, `ChargesAreFinal`, and `SalesAreFinal` as action properties in the same run, so the
equivalence is checked, not assumed. The whole check takes about 75 s.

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

Commit `d112b98` (the fixed confirm flow, with the review fixes). Each model action is one atomic step of the code.

| Model | Code |
| --- | --- |
| `StartHold(b)`, `StartConfirm(b)` | A client sends `POST /seats/:id/holds` or `POST /seats/:id/holds/:holdId/confirm`, only while the server is up. A client may confirm again while an earlier confirm is still running, which covers a retry after a timeout. The model leaves out some client actions; see "What stays unverified". |
| `HoldRead(b)` | `src/booking.ts:78`: `store.get` in `hold`. |
| `HoldWrite(b)` | `src/booking.ts:82-95`: the clock check in `isFree` (`src/booking.ts:174`), then `compareAndSet` to `held`. |
| `ConfirmRead(s)` | `src/booking.ts:99`: `store.get` in `confirm`. |
| `ConfirmCheck(s)` | `src/booking.ts:100-123`: the replay of a sold seat, the retry of a seat in `paying`, the owner and expiry checks, then `compareAndSet` to `paying`, which returns the version of the `paying` record. |
| `ConfirmCharge(s)` | `src/booking.ts:154-163`: `#chargeUntilAnswered` sends the charge. The idempotency key is the hold id. A call that throws or fails counts as no answer. |
| `ConfirmResend(s)` | `src/booking.ts:164`: every `chargeTimeoutMs` until an answer arrives, `setInterval` sends the charge again with the same key. Earlier attempts can still answer. |
| `ConfirmReceive(s)` | `src/booking.ts:158-159` and `166`: the first attempt that answers resolves `answer`, and `await answer.promise` ends the wait. The model enables this step as soon as the gateway has decided, so the code must not drop the answer of an attempt that is slower than the timeout. |
| `ConfirmSettle(s)` | `src/booking.ts:137-146`: `compareAndSet` to `sold` or, on a decline, back to `available`. |
| `ConfirmReread(s)` | `src/booking.ts:147-151`: after a failed `compareAndSet`, read the seat and return the ticket if it is sold under this hold. |
| `RecoverRead`, then the `Recovery` slot | `src/booking.ts:126-135`: `recover` scans the store and runs `#settle` for each seat in `paying`. The `Recovery` slot reuses `ConfirmCharge` to `ConfirmReread`. |
| `RecoverDone` | `src/main.ts:23`: the server awaits `recover` before it listens. |
| `Gateway(h)` | `src/payments.ts:36-48`: the gateway decides an idempotency key once. |
| `Expire` | The clock passes the hold's `expiresAt`. Only a `held` seat expires: `isFree` ignores `paying`. |
| `Crash` | The process dies, and recovery runs before new requests. `MemoryStore` stands in for a database that survives. |
| `fresh` in `hread` and `rd` | `src/store.ts:19-27`. `compareAndSet` succeeds exactly when no write happened since the read, because versions only increase. On success it returns the new version, so a writer knows the version of its own write and stays fresh. The model keeps those facts instead of the version number. |

Two abstractions keep the model small, and neither removes a behavior that a property can observe:

- `HoldWrite` and `ConfirmCheck` each combine a clock check with the `compareAndSet` that follows it. A write
  between the two makes the `compareAndSet` fail either way. A hold that expires between them can no longer be taken,
  because it now sits in `paying` or was already replaced.
- When a request finishes, the model resets its local copies (`rd`, `hold`, `out`, `hread`). Nothing reads them
  afterwards.

The naive version of this model, at commit `4f6f8d3`, modeled the code at `710a7c7`.

## Results

TLC 2.19 ran with 12 workers on an Apple M4 Pro.

### Fixed confirm flow

| Property | Result |
| --- | --- |
| S1, S2, S3, `TypeOK`, no deadlock | No violation within the bounds: 1,865,241 distinct states, depth 48. |
| L2, L3, and the action properties `SlotsRunOnce`, `ChargesAreFinal`, `SalesAreFinal` | No violation within the bounds. Safety and liveness run together in about 80 s. |
| A1, A2 | No counterexample within scope 3. |
| P1, P2 | Proved for all inputs. The proofs use only the axioms `propext` and `Quot.sound`, and no `sorry`. |

### Naive confirm (code at `710a7c7`, model at `4f6f8d3`)

| Property | Result |
| --- | --- |
| S3 `PaymentKeepsSeat` | **Violated.** Ana holds the seat. Her confirm checks the hold and sends the charge. The hold expires while the gateway works, and Ben's hold request, which read the seat a moment earlier, takes the seat. The gateway then charges Ana. Her `compareAndSet` fails, and she gets `conflict`: she paid and has no seat. `test/regressions.test.ts` replays this on the real code and fails. |
| L3 `ChargeFulfilled` | **Violated.** Ana's charge goes through, but the answer is slow. Her client retries, and the first request times out with a 504. The hold expires, the retry is rejected with `hold-expired`, and Ben takes the seat. Nothing will ever give Ana the seat or her money back. |
| S1 `NoDoubleSale`, S2 `ChargedOnce` | No violation within the bounds (2,602,249 distinct states, 11 s). The final `compareAndSet` prevents a double sale, and the hold id as idempotency key prevents a double charge. |
| L2 `ConfirmReturns` | No violation within the bounds (342 s with the direct leads-to form). |
| A1, A2 | No counterexample within scope 3. |
| P1, P2 | Proved. |

The fix, in `src/booking.ts`:

- Before it charges, confirm moves the seat from `held` to `paying` with `compareAndSet`. A `paying` seat never
  expires and cannot be held, so nobody can take it while the gateway works (S3).
- `#chargeUntilAnswered` sends the charge again with the same key after a timeout, until the gateway answers. A retry
  that finds the seat in `paying` joins the same charge instead of rejecting it (L3, S2).
- A decline puts the seat back to `available`.
- `recover` runs before the server listens, and settles every seat left in `paying` by a crash (L3).

### Property-based test

`test/interleavings.test.ts` checks S1, S2, and S3 on the real code. It uses fast-check's scheduler to run up to three
buyers, retries, declines, and one hold expiry in a random order of store operations and gateway calls. On the fixed
code it passes 1,000 runs. On the naive code it fails, typically after 250 to 450 runs. An earlier version of the test
ran each store call as soon as it was made. It passed 20,000 runs on the naive code, because a hold could then never
read the seat after another hold had expired. TLC found the bug in about one second.

## Witnesses

Each witness is an invariant that says a goal is never reached. TLC must violate it, which shows that the model
reaches the states the properties are about.

| Witness | Goal it reaches |
| --- | --- |
| `BookingWitnessTicket.cfg` (`NoTicketIssued`) | A buyer receives a ticket. |
| `BookingWitnessTakeover.cfg` (`NoTakeover`) | A buyer takes a seat after another buyer's hold expires. |
| `BookingWitnessRetry.cfg` (`NoConcurrentCharge`) | A buyer's original confirm and its retry wait on the same charge at once. |
| `BookingWitnessRecovery.cfg` (`NoRecoveredCharge`) | After a crash, recovery finds a seat in `paying` and receives an accepted charge for it. |
| `Access.als` runs | Staff refund another buyer's ticket. A holder refunds a ticket that someone else bought. A member of the host org cannot refund. |
| `Split.lean` example | `splitCents 1000 3 = [334, 333, 333]`, and `0 < 3`, so the hypothesis of `splitCents_sum` can hold. |

## Mutants

Each mutant is one realistic bug, planted in a temporary copy of a model. Each ran once through `formal/verify.sh` as
a `violation` row, and every check failed as it should. The copies were then deleted.

| Property | Planted bug | Result |
| --- | --- | --- |
| S1 | The replay of a sold seat returns a ticket without checking that the sale is under this hold. | `NoDoubleSale` violated: a buyer whose hold was taken over gets a ticket for someone else's sale. |
| S2 | The gateway ignores the idempotency key, which is the same as the server sending a new key on each attempt. | `ChargedOnce` violated: a resend after a timeout charges a second time. |
| S3 | A `paying` seat can expire and be taken, as if `isFree` checked `expiresAt` for any status. | `PaymentKeepsSeat` violated: another buyer takes the seat after the payment is accepted. |
| L2 | After a failed `compareAndSet`, settle retries with the same stale version instead of returning. | `ConfirmReturns` violated: two settles loop forever after a decline. |
| L3 | `main.ts` does not call `recover` before it listens. | `ChargeFulfilled` violated: after a crash, an accepted charge leaves the seat in `paying` forever. |
| A1 | `refundStaff` drops the host-org match. | `StaffStayInTheirOrg` and `BuyersRefundOnlyOwnUnstartedTickets` both have counterexamples. |
| A2 | The owner rule checks the purchaser instead of the current holder. | Both Alloy checks have counterexamples. |
| P1 | Off by one: `i ≤ total % parts`. | The build fails: the `decide` example finds the parts are wrong, and the sum proof no longer goes through. |
| P2 | The whole remainder goes to the first person. | `splitCents_fair` fails (`omega` finds a counterexample). The sum proof also stops, because its rewrite lemma no longer matches the changed definition, although this mutant still adds up. |

## Independent review

After every check passed, a reviewer from another model family compared the code with the model. It found two
code bugs that TLC could not find, because the model already assumed the correct behavior. Each now has a regression
test that failed before the fix.

| Finding | Why TLC missed it | Fix | Regression test |
| --- | --- | --- | --- |
| The charge retry dropped the answer of each attempt that timed out. A gateway whose answers always arrive after the timeout kept confirm and recovery retrying forever, which breaks L2 and L3. | `ConfirmReceive` is enabled as soon as the gateway decides, whichever attempt the answer belongs to. | `#chargeUntilAnswered` waits on every attempt it sent. | `L2, L3: a gateway that always answers after the timeout still completes the confirm` |
| Confirm guessed the version of its `paying` record as the read version plus 1. With a store that numbers versions differently, the final `compareAndSet` failed: the buyer was charged, got `conflict`, and the seat stayed in `paying`. | The `fresh` flag assumes that a writer knows the version of its own write. | `compareAndSet` returns the new version, and confirm uses it. | `L3: confirm settles with the version the store returns, not a guessed one` |

The review also found that the L3 regression test never timed out, so it did not replay the L3 trace. The test
`L3: a charge whose answer is lost to a timeout still sells the seat after the hold expires` now has the gateway
accept the charge and never answer the first attempt. The hold expires while the seat is `paying`, and the sale
completes after the expiry through a resend. The test fails on the naive code with `GatewayTimeoutError`. The other
findings corrected claims in the README and the diagrams.

A re-check of these fixes found that the first version of the retry fix raced every attempt with
`Promise.race`. One attempt that failed at once made every later race fail, a late error from an old attempt
aborted a newer attempt that would have succeeded, a call that threw synchronously skipped the retry, and each
resend added a handler to every pending attempt. Now each attempt that answers resolves one shared promise, and an
attempt that throws or fails counts as no answer. The tests
`L2, L3: a gateway call that throws or fails at once does not stop the retry` and
`L2, L3: a late error from an earlier attempt does not abort a later attempt that succeeds` failed before that
change.

A second re-check found that each timeout still added one listener to the shared promise, so a gateway that kept
failing made memory grow until an answer arrived. The code now awaits the answer once and sends each resend from a
`setInterval` timer, which it clears when the answer arrives. A probe with 50 failed calls before a success counted
51 listeners before the change and none after it. This last change was not re-checked by the reviewer.

## What stays unverified

- TLC and Alloy results hold only within the bounds above: 2 buyers, 1 seat, 2 holds and 2 confirms per buyer, and
  1 crash for TLA+, and scope 3 for Alloy. A bug that needs a third buyer or a second crash would not show up.
- The model is written by hand from the code. Nothing checks mechanically that `src/booking.ts` matches it. The map
  above, the regression tests, and the property-based test are the links between them.
- The model treats each store call as atomic and the store and gateway as durable. `MemoryStore` is atomic within
  one process but loses everything on restart. `src/main.ts` starts with a new `MemoryStore` and a new
  `FakeGateway`, so after a real restart `recover` finds nothing. The crash test runs recovery on the same store and
  gateway objects, as the model assumes. A real deployment needs a durable database with an atomic compare-and-set
  that returns the new version.
- One server instance. With two instances, `recover` could run while another instance serves the same seat. The
  model does not cover that.
- The model has no gateway errors. The code treats a failed gateway call like a timeout: it waits for the timeout
  and sends again with the same key. A gateway that keeps failing keeps the request open and the seat in `paying`.
- `#chargeUntilAnswered` sends one attempt per timeout period, without a limit, and any attempt that answers ends
  the wait. That matches the fairness assumption ("the gateway eventually answers"). A gateway that never answers
  keeps the request open.
- The model leaves out some client actions that the HTTP API accepts. A buyer who has a ticket sends no more holds
  or confirms. A buyer does not start a hold while one of their confirms is running, and does not confirm while
  their own hold request is running. TLC does not check these orders.
- Buyers are not authenticated. Anyone who knows a hold id and the buyer name can confirm it.
- The Lean proof is about natural numbers. `splitCents` in TypeScript uses floating-point `Math.floor` and `%` on
  safe integers, which the property-based test samples but does not prove.
- The Alloy model does not cover tickets for an unknown event (the code returns `false`) or the scanner role
  beyond its permission table.

## Keeping the model true

When you change code that the map above names, update `tla/Booking.tla` in the same change and run
`sh formal/verify.sh`. When a check fails, read the trace and decide whether the code or the model is wrong. Fix the
model only to match the code, never to make a property pass. Turn every counterexample that exposes a code bug into
a test in `test/regressions.test.ts`.
