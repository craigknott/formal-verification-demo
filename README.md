<img src="assets/icon.svg" width="64" height="64" alt="">

# formal-verification-demo

This repository shows formal verification finding real bugs in a small codebase that already passed its tests.

`seatlock` is a ticket-booking HTTP service. A buyer holds a seat for one minute, then confirms the hold and pays.
The first version passed all of its unit, HTTP, and property-based tests. A TLA+ model checker then found, in under a
second, a way for a buyer to pay and get no seat. A second check found another way in three seconds. The fix is on
the branch `fix/confirm-lost-payments`, and every check passes there.

The demo uses all three tools of the `formal-verification` skill:

| Tool | What it checks here | Kind of result |
| --- | --- | --- |
| TLA+, checked by TLC | Every order of holds, confirms, hold expiry, client retries, slow payments, and a server crash | No violation within the bounds |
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
7. **Run in CI.** `pnpm verify` runs the typecheck, the tests, and all seven formal checks on every push and pull
   request.

## The service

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
Within those bounds it checks every possible order of events.

## What TLC found in the first version

The first version of confirm reads the seat, checks the hold, charges the buyer, and then writes `sold` with
`compareAndSet`. Each step is correct on its own. The bugs are in what can happen between them.

### Bug 1 (S3): the hold expires during the charge

![Sequence diagram: Ana confirms and seatlock sends her charge. While the gateway works, Ana's hold expires and Ben holds the seat. The gateway charges Ana, the final compareAndSet fails, and Ana gets 409 conflict.](docs/images/bug-s3-expiry-during-charge.svg)

The charge takes time, and the seat stays in `held` while it runs. If the hold expires during the charge, another
buyer can take the seat. The version check then does its job: Ana's write fails, so the seat is not sold twice. But
the gateway has already charged Ana, and she gets `409 conflict`.

TLC reported `Invariant PaymentKeepsSeat is violated` after exploring 4,253 states, with a trace of 12 states. The
test `S3: a payment accepted after the hold expires still gets the seat` replays it on the real code.

### Bug 2 (L3): a timeout loses an accepted payment

![Sequence diagram: the gateway charges Ana but answers slowly. Request 1 times out with 504 and the late answer is dropped. Ana's hold expires, her retry is rejected as hold-expired, and Ben takes the seat.](docs/images/bug-l3-timeout-loses-payment.svg)

This bug needs no race with another buyer. The gateway charges Ana, but the answer arrives after the request gave up.
Her retry comes after the hold expired, so it is rejected. No request is left that will finish the sale or refund the
money. TLC shows this as a run where the system stops with Ana charged and the seat not sold to her.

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
when it cannot. TLC checks every order within the bounds, and it prints the steps that lead to each violation.

## The fix

![Two state diagrams. Before: available, held, sold, where confirm charges while the seat is held. After: a new paying state between held and sold that never expires.](docs/images/seat-states.svg)

The fix in [`src/booking.ts`](src/booking.ts) adds one seat state, `paying`:

- **Reserve, then charge.** Confirm first moves the seat from `held` to `paying` with `compareAndSet`. A `paying` seat
  never expires and cannot be held, so nobody can take it during the charge. This fixes S3.
- **Retry until the gateway answers.** After a timeout, confirm sends the charge again with the same idempotency key.
  The gateway returns the first answer, so the buyer is still charged once (S2). A client retry that finds the seat
  in `paying` joins the same charge instead of failing. This fixes L3.
- **A decline frees the seat.** The seat goes back to `available`.
- **Recover after a crash.** Before the server accepts requests, `recover()` finds every seat left in `paying` and
  finishes its charge. Without this, a crash during a charge would break L3 again.

The model changed in the same commit, so the model in each commit describes the code in that commit.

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

## Branches and CI

| Where | What it contains | CI |
| --- | --- | --- |
| Commits `dd77b7e` and `710a7c7` | The first version of the service, and a fix that hides hold ids from `GET /seats/:id`. | Not run. |
| Commit `4f6f8d3` | The models. TLC finds the two bugs, and the S3 regression test fails. | [Fails on purpose](https://github.com/craigknott/formal-verification-demo/actions/runs/47019195647): `PaymentKeepsSeat` is violated, and 1 of 24 tests fails. |
| Branch `fix/confirm-lost-payments` | The fix, the updated model, new tests, and this README. | Passes. |

## What is not verified

- TLC and Alloy check only within their bounds. A bug that needs 3 buyers or 2 crashes would not show up.
- The model is written by hand. Nothing checks mechanically that `src/booking.ts` matches it. The model-to-code map
  and the regression tests are the link.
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
