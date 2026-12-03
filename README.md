<img src="assets/icon.svg" width="64" height="64" alt="">

# formal-verification-demo

[![CI on main](https://github.com/craigknott/formal-verification-demo/actions/workflows/verify.yml/badge.svg?branch=main)](https://github.com/craigknott/formal-verification-demo/actions/workflows/verify.yml?query=branch%3Amain)

This repository shows formal verification finding real bugs in a small codebase that already passed its tests.

`seatlock` is a ticket-booking HTTP service. A buyer holds a seat for one minute, then confirms the hold and pays.
The first version passed all of its unit, HTTP, and property-based tests. A TLA+ model checker then found, in under a
second, a way for a buyer to pay and get no seat. A second check found another way in three seconds. The fix came in
[pull request #2](https://github.com/craigknott/formal-verification-demo/pull/2), and every check passes after it.

The demo uses all three tools of the `formal-verification` skill:

| Tool | What it checks here | Kind of result |
| --- | --- | --- |
| TLA+, checked by TLC | Every order the model allows of holds, confirms, hold expiry, client retries, slow payments, and a server crash | No violation within the bounds |
| Alloy | Every small combination of orgs, staff roles, events, and tickets, against the refund rules | No counterexample within the scope |
| Lean | The group payment split adds up and stays fair | A proof for every input |

## How it works

![The workflow: confirm properties, model the code, check the model. A violation leads to a replayed trace and a fix. No violation leads to testing the checks and running them in CI.](docs/images/how-it-works.svg)

1. **Confirm the properties.** The rules are written in plain words and agreed before any model exists. For
   example: "if a payment is accepted, the buyer gets the seat".
2. **Model the code.** [`formal/tla/Booking.tla`](formal/tla/Booking.tla) describes the confirm flow as a state
   machine. Each `await` in [`src/booking.ts`](src/booking.ts) is one step, so other requests, the clock, and a crash
   can act between any two steps.
3. **Check the model.** TLC visits every reachable state within the bounds and tests each property in each one.
4. **Replay the trace.** When TLC finds a violation, it prints the exact steps. A test in
   [`test/regressions.test.ts`](test/regressions.test.ts) repeats those steps on the real code and fails.
5. **Fix the code and the model together**, in one commit, then check again.
6. **Test the checks.** A check that cannot fail proves nothing. Each property has a *witness*, a goal state that the
   checker must reach, and a *mutant*, a planted bug that the checker must catch.
7. **Run in CI.** GitHub Actions runs the typecheck, the tests, and all seven formal checks on every pull request and
   every push to `main`. `pnpm verify` runs the same checks locally.

After that, a reviewer from another model family compared the model with the code. It found two more bugs that the
model could not show. See [What the independent review found](#what-the-independent-review-found).

## The service

![Architecture: a buyer calls the HTTP server, which calls BookingService. BookingService uses the versioned store, the payment gateway, and the clock; this part is inside the TLA+ model. The refund rules and the payment split are library modules checked with Alloy and Lean.](docs/images/architecture.svg)

The dashed region is the part the TLA+ model covers: the booking logic and everything it waits on. The model leaves
out the HTTP layer. The refund rules and the payment split are library code, checked with Alloy and Lean.

| Request | What happens |
| --- | --- |
| `POST /seats/:id/holds` | Reads the seat. If it is free, writes `held` for this buyer with an expiry one minute ahead. |
| `POST /seats/:id/holds/:holdId/confirm` | Checks the hold, charges the buyer, marks the seat `sold`, and returns a ticket. |
| `GET /seats/:id` | Returns the seat status. It does not show the hold id or the buyer. |

Two details matter for the bugs:

- The store is versioned. `compareAndSet(seat, version, value)` writes only if nobody wrote since that version was
  read. This is how two buyers are kept from taking the same seat.
- The payment gateway is idempotent. The hold id is the idempotency key, so the same hold is never charged twice. The
  gateway can be slow, and confirm stops waiting after a timeout (2 seconds in [`src/main.ts`](src/main.ts)).

## The properties

These were confirmed before any model was written. The IDs are used in the code, the tests, and the models.

| ID | Property |
| --- | --- |
| S1 | A seat is never sold to two buyers. |
| S2 | A buyer is never charged twice for one hold, even when the client retries. |
| S3 | A payment is accepted only while the buyer's hold is on the seat, and from then on the seat stays with that hold. |
| L1 | Every successful charge ends as a ticket or a refund. |
| L2 | Every confirm request returns a ticket or a rejection, unless a crash kills it. |
| L3 | Every accepted payment ends with the seat sold to that buyer, even across a server crash. L3 implies L1. |
| A1, A2 | Staff refund only tickets for their own org's events. A buyer refunds only their own ticket, before the event. |
| P1, P2 | A group payment split adds up to the total, and no two parts differ by more than one cent. |

S stands for safety (something bad never happens) and L for liveness (something good eventually happens).

TLC checks the booking flow with 2 buyers, 1 seat, up to 2 holds and 2 confirm requests per buyer, and 1 server crash.
Within those bounds it checks every order of the events that the model allows. The model leaves out a few client
actions that the API accepts, for example a buyer who already has a ticket confirming again.
[`formal/README.md`](formal/README.md) lists them.

## What TLC found in the first version

The first version of confirm reads the seat, checks the hold, charges the buyer, and then writes `sold` with
`compareAndSet`. Each step is correct on its own. The bugs are in what can happen between them.

![The naive confirm code next to the TLA+ actions that model it: ConfirmRead, ConfirmCheck, ConfirmReceive or ConfirmTimeout, and ConfirmWrite. Other buyers, hold expiry, the gateway, and a crash can act between any two steps.](docs/images/code-to-model.svg)

The model turns each `await` in the code into one step, because other requests can run while confirm waits. TLC then
tries every other action between those steps: another buyer's hold, the hold expiring, the gateway answering, or a
crash. The gap between step 2 and step 4 is where both bugs live.

### Bug 1 (S3): the hold expires during the charge

![Sequence diagram: Ana confirms and seatlock sends her charge. While the gateway works, Ana's hold expires and Ben holds the seat. The gateway charges Ana, the final compareAndSet fails, and Ana gets 409 conflict.](docs/images/bug-s3-expiry-during-charge.svg)

The charge takes time, and the seat stays in `held` while it runs. If the hold expires during the charge, another
buyer can take the seat. The version check then does its job: Ana's write fails, so the seat is not sold twice. But
the gateway has already charged Ana, and she gets `409 conflict`.

The charge times out after 2 seconds, so this happens when Ana confirms just before her hold expires. The diagram
simplifies TLC's trace a little: in the trace, Ben reads the seat before the expiry and writes it after.

Here is TLC's output for the first version, trimmed. Unchanged variables are left out, and the notes on the right
are added. `b1` is Ana, `b2` is Ben, and `<<b1, 1>>` is Ana's first hold.

```text
Error: Invariant PaymentKeepsSeat is violated.
Error: The behavior up to this point is:
State 1: <Initial predicate>
/\ seat = [status |-> "available", hold |-> NoHold]
State 2: <StartHold …>                                  Ana starts a hold
State 3: <StartHold …>                                  Ben starts a hold
State 4: <HoldRead …>                                   Ana reads the seat
State 5: <HoldWrite …>
/\ seat = [status |-> "held", hold |-> <<b1, 1>>]       Ana holds the seat
State 6: <StartConfirm …>                               Ana confirms
State 7: <HoldRead …>                                   Ben reads the seat, held by Ana
State 8: <ConfirmRead …>                                Ana's confirm reads the seat
State 9: <ConfirmCheck …>
/\ net = {<<b1, 1>>}                                    the hold is valid, the charge is sent
State 10: <Gateway …>
/\ gw = ( <<b1, 1>> :> "charged" @@ … )                 the gateway charges Ana
State 11: <Expire …>
/\ expired = {<<b1, 1>>}                                Ana's hold expires
State 12: <HoldWrite …>
/\ seat = [status |-> "held", hold |-> <<b2, 1>>]       Ben's write takes the seat
```

TLC searches breadth-first, so this is a shortest trace: 12 states. The number of states it explores before it stops
varies between runs, because TLC uses several workers; one run explored 2,712.

The test `S3: a payment accepted after the hold expires still gets the seat` replays this on the real code.

### Bug 2 (L3): a timeout loses an accepted payment

![Sequence diagram: the gateway charges Ana but answers slowly. Request 1 times out with 504 and the late answer is dropped. Ana's hold expires, her retry is rejected as hold-expired, and Ben takes the seat.](docs/images/bug-l3-timeout-loses-payment.svg)

This bug needs no race with another buyer. The gateway charges Ana, but the answer arrives after the request gave up.
Her retry comes after the hold expired, so it is rejected. No request is left that will finish the sale or refund the
money. TLC shows this as a run where the system stops with Ana charged and the seat not sold to her.

The diagram shows one order that triggers the bug. TLC can print a different order on each run, because it uses
several workers. In one run, no retry was needed at all: the first request times out, the hold expires, and nothing
ever completes Ana's payment. The test
`L3: a charge whose answer is lost to a timeout still sells the seat after the hold expires` replays the lost answer
on the real code.

### Why the tests missed them

Each unit test runs one fixed order of events, and none of them put the expiry inside the charge. To compare, a
property-based test was added later that runs random interleavings of the real code
([`test/interleavings.test.ts`](test/interleavings.test.ts)).

| Method | Result on the first version |
| --- | --- |
| Unit and HTTP tests | All pass. |
| Property-based test, first attempt | Passed 20,000 runs. It ran each store call as soon as it was made, which ruled out the bad order. |
| Property-based test, with delayed store calls | Fails, typically after 250 to 450 runs. |
| TLC | S3 violated in under a second. L3 violated in 3 seconds. |

Random testing can find this kind of bug, but only if its scheduler can produce the bad order, and nothing tells you
when it cannot. TLC checks every order that the model allows within the bounds, and it prints the steps that lead to
each violation.

## The fix

![Two state diagrams. Before: available, held, sold, where confirm charges while the seat is held. After: a new paying state between held and sold that never expires.](docs/images/seat-states.svg)

The fix in [`src/booking.ts`](src/booking.ts) adds one seat state, `paying`:

- **Reserve, then charge.** Confirm first moves the seat from `held` to `paying` with `compareAndSet`. A `paying` seat
  never expires and cannot be held, so nobody can take it during the charge. This fixes S3.
- **Retry until the gateway answers.** After a timeout, confirm sends the charge again with the same idempotency key.
  The gateway returns the first answer, so the buyer is still charged once (S2). A client retry that finds the seat
  in `paying` joins the same charge instead of failing. Any attempt that answers ends the wait, even one that
  timed out earlier, so a gateway that always answers late still completes it. A failed attempt counts as no
  answer. This fixes L3.
- **A decline frees the seat.** The seat goes back to `available`.
- **Recover after a crash.** Before the server accepts requests, `recover()` finds every seat left in `paying` and
  finishes its charge. Without this, a crash during a charge would break L3 again. This needs a durable store. The
  demo's `MemoryStore` is lost when the process exits, so the crash test runs recovery on the same store object, as
  the model assumes.

The model changed in the same commit as the code. The independent review later found two places where the code still did
not match it (see below).

## Results after the fix

| Properties | Tool | Result |
| --- | --- | --- |
| S1, S2, S3, L2, L3 | TLA+ (TLC) | No violation within the bounds. 1,865,241 distinct states, about 80 seconds on an Apple M4 Pro. |
| A1, A2 | Alloy | No counterexample with up to 3 of each kind of object. |
| P1, P2 | Lean | Proved for all inputs, with no `sorry` and only standard axioms. |

L1 follows from L3, so it is not checked separately.

### Proof that the checks can fail

| Kind | What it shows | Result |
| --- | --- | --- |
| Witnesses | TLC reaches a ticket, a takeover after expiry, a retry joining a charge, and a recovery after a crash. Alloy finds the refund cases the rules allow and block. A Lean example shows that the proof's assumption can hold. | Each one reaches its goal. |
| Mutants | One realistic bug per property, planted in a copy of a model. For example, a `paying` seat that can expire, or a server that skips `recover()`. | All 9 caught. |

[`formal/README.md`](formal/README.md) lists every property, the model-to-code map, each witness and mutant, and
the full results.

## What the independent review found

After every check passed, a reviewer from another model family read the code against the model. It found two code
bugs that TLC could not find, because the model already assumed the correct behavior:

| Bug | What the model assumed | Fix |
| --- | --- | --- |
| Each charge attempt that timed out dropped its answer. A gateway that always answered after the timeout kept confirm retrying forever, which breaks L2 and L3. | A confirm receives the gateway's answer once the gateway has decided, whichever attempt it belongs to. | Any attempt that answers ends the wait. A failed attempt counts as no answer. |
| Confirm guessed the version of its own `paying` record as the read version plus 1. With a store that numbers versions differently, the buyer was charged, got `conflict`, and the seat stayed in `paying`. | A writer knows the version of its own write. | `compareAndSet` returns the new version, and confirm uses it. |

Both bugs have regression tests in [`test/regressions.test.ts`](test/regressions.test.ts) that failed before the fix.
The review also found claims in this README and the diagrams that went further than the evidence, and those are
corrected. A re-check of the fixes found that the first version of the retry fix let one failed attempt stop the
retry or end it with an error. Two more tests cover that. A second re-check found that a gateway that kept failing
made memory grow with each retry, which is also fixed. [`formal/README.md`](formal/README.md) has the details.

A model checker proves things about the model. Whether the code matches the model needs its own checks: the
model-to-code map, tests that replay each trace, and a review that reads both.

## Branches and CI

| Where | What it contains | CI |
| --- | --- | --- |
| `main`, before the fix | The first version of the service (`dd77b7e`), a fix that hides hold ids from `GET /seats/:id` (`710a7c7`), the models (`4f6f8d3`), and a README that tells the story up to the bugs. | Fails on purpose: `PaymentKeepsSeat` is violated, and 1 of 24 tests fails. |
| [Pull request #2](https://github.com/craigknott/formal-verification-demo/pull/2), branch `fix/confirm-lost-payments` | The fix, the updated model, new tests, the fixes from the independent review, and this README. | Passes: 34 tests and 7 formal checks. |

## What is not verified

- TLC and Alloy check only within their bounds. A bug that needs 3 buyers or 2 crashes would not show up.
- The model is written by hand. Nothing checks mechanically that `src/booking.ts` matches it. The model-to-code map,
  the regression tests, and the review are the link.
- The model leaves out some client actions that the API accepts, such as a confirm after the buyer has a ticket.
- The store is in memory. A real deployment needs a durable database with an atomic compare-and-set.
- The model has one server instance. Two instances running `recover()` at once are not covered.
- Buyers are not authenticated. Anyone who knows a hold id and the buyer name can confirm it.

## Run it

```sh
pnpm install
pnpm verify
pnpm start
curl -X POST localhost:3000/seats/A1/holds -d '{"buyer":"ana"}'
curl -X POST localhost:3000/seats/A1/holds/<holdId>/confirm -d '{"buyer":"ana"}'
curl localhost:3000/seats/A1
```

`pnpm verify` needs Java 17 or newer and elan (for Lean). See [`AGENTS.md`](AGENTS.md). Run one formal check with
`sh formal/verify.sh <path-filter>`.

The diagrams are SVG files in [`docs/images`](docs/images).
