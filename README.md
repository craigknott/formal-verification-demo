<img src="assets/icon.svg" width="64" height="64" alt="">

# formal-verification-demo

[![CI on main](https://github.com/craigknott/formal-verification-demo/actions/workflows/verify.yml/badge.svg?branch=main)](https://github.com/craigknott/formal-verification-demo/actions/workflows/verify.yml?query=branch%3Amain)
[![CI on the fix](https://github.com/craigknott/formal-verification-demo/actions/workflows/verify.yml/badge.svg?branch=fix%2Fconfirm-lost-payments)](https://github.com/craigknott/formal-verification-demo/pull/2)

> [!IMPORTANT]
> This is `main`, the **before** state: the first version of `seatlock` and the formal models that check it. CI
> fails here on purpose, because the model checker finds two ways a buyer can pay and get no seat.
> **The fix is in [pull request #2](https://github.com/craigknott/formal-verification-demo/pull/2)**, where every
> check passes.

This repository shows formal verification finding real bugs in a small codebase that already passed its tests.

`seatlock` is a ticket-booking HTTP service. A buyer holds a seat for one minute, then confirms the hold and pays.
This first version passed all of its unit, HTTP, and property-based tests. A TLA+ model checker then found, in under
a second, a way for a buyer to pay and get no seat. A second check found another way in three seconds.

The demo uses all three tools of the `formal-verification` skill:

| Tool | What it checks here | Kind of result |
| --- | --- | --- |
| TLA+, checked by TLC | Every order the model allows of holds, confirms, hold expiry, client retries, slow payments, and a server crash | No violation within the bounds, or a trace that breaks a property |
| Alloy | Every small combination of orgs, staff roles, events, and tickets, against the refund rules | No counterexample within the scope |
| Lean | The group payment split adds up and stays fair | A proof for every input |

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
7. **Run in CI.** GitHub Actions runs the typecheck, the tests, and the formal checks on every pull request and every
   push to `main`. `pnpm verify` runs the same checks locally.

This branch stops at step 4: TLC has found the bugs, and the regression test fails. Steps 5 to 7 happen in
[pull request #2](https://github.com/craigknott/formal-verification-demo/pull/2).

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

## From code to model

![The naive confirm code next to the TLA+ actions that model it: ConfirmRead, ConfirmCheck, ConfirmReceive or ConfirmTimeout, and ConfirmWrite. Other buyers, hold expiry, the gateway, and a crash can act between any two steps.](docs/images/code-to-model.svg)

Confirm reads the seat, checks the hold, charges the buyer, and then writes `sold` with `compareAndSet`. Each step is
correct on its own. The model turns each `await` into one step, because other requests can run while confirm waits.
TLC then tries every other action between those steps: another buyer's hold, the hold expiring, the gateway
answering, or a crash. The gap between step 2 and step 4 is where both bugs live.
[`formal/README.md`](formal/README.md) maps every model action to the lines of code it stands for.

## What TLC finds

### Bug 1 (S3): the hold expires during the charge

![Sequence diagram: Ana confirms and seatlock sends her charge. While the gateway works, Ana's hold expires and Ben holds the seat. The gateway charges Ana, the final compareAndSet fails, and Ana gets 409 conflict.](docs/images/bug-s3-expiry-during-charge.svg)

The charge takes time, and the seat stays in `held` while it runs. If the hold expires during the charge, another
buyer can take the seat. The version check then does its job: Ana's write fails, so the seat is not sold twice. But
the gateway has already charged Ana, and she gets `409 conflict`.

The charge times out after 2 seconds, so this happens when Ana confirms just before her hold expires. The diagram
simplifies TLC's trace a little: in the trace, Ben reads the seat before the expiry and writes it after.

Here is TLC's output, trimmed. Unchanged variables are left out, and the notes on the right are added. `b1` is Ana,
`b2` is Ben, and `<<b1, 1>>` is Ana's first hold.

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

The test `S3: a payment accepted after the hold expires still gets the seat` replays this trace on the real code. It
fails on this branch, which is why CI is red.

### Bug 2 (L3): a timeout loses an accepted payment

![Sequence diagram: the gateway charges Ana but answers slowly. Request 1 times out with 504 and the late answer is dropped. Ana's hold expires, her retry is rejected as hold-expired, and Ben takes the seat.](docs/images/bug-l3-timeout-loses-payment.svg)

This bug needs no race with another buyer. The gateway charges Ana, but the answer arrives after the request gave up.
Her retry comes after the hold expired, so it is rejected. No request is left that will finish the sale or refund the
money. TLC shows this as a run where the system stops with Ana charged and the seat not sold to her.

The diagram shows one order that triggers the bug. TLC can print a different order on each run, because it uses
several workers. In one run, no retry was needed at all: the first request times out, the hold expires, and nothing
ever completes Ana's payment.

### Why the tests miss them

Each unit test runs one fixed order of events, and none of them puts the expiry inside the charge. For comparison,
pull request #2 adds a property-based test that runs random interleavings of the real code.

| Method | Result on this version |
| --- | --- |
| Unit and HTTP tests | All pass. |
| Property-based test, first attempt | Passed 20,000 runs. It ran each store call as soon as it was made, which ruled out the bad order. |
| Property-based test, with delayed store calls | Fails, typically after 250 to 450 runs. |
| TLC | S3 violated in under a second. L3 violated in 3 seconds. |

Random testing can find this kind of bug, but only if its scheduler can produce the bad order, and nothing tells you
when it cannot. TLC checks every order that the model allows within the bounds, and it prints the steps that lead to
each violation.

## The fix, in pull request #2

![Two state diagrams. Before: available, held, sold, where confirm charges while the seat is held. After: a new paying state between held and sold that never expires.](docs/images/seat-states.svg)

[Pull request #2](https://github.com/craigknott/formal-verification-demo/pull/2) adds one seat state, `paying`:

- **Reserve, then charge.** Confirm first moves the seat from `held` to `paying` with `compareAndSet`. A `paying` seat
  never expires and cannot be held, so nobody can take it during the charge. This fixes S3.
- **Retry until the gateway answers.** Confirm sends the charge again with the same idempotency key until any attempt
  answers. A client retry that finds the seat in `paying` joins the same charge. This fixes L3.
- **A decline frees the seat**, and **recovery after a crash** settles any seat left in `paying` before the server
  accepts requests.

After the fix, TLC finds no violation of S1, S2, S3, L2, or L3 in 1,865,241 states. Every witness reaches its goal,
and every planted bug is caught. An independent review from another model family then found two more bugs that TLC
could not see, because the model already assumed the right behavior. The pull request fixes those too and explains
why a model checker needs that kind of review.

To see the fixed version locally:

```sh
git switch fix/confirm-lost-payments
pnpm verify
```

## Run it

```sh
pnpm install
pnpm test
sh formal/verify.sh formal/tla
pnpm start
curl -X POST localhost:3000/seats/A1/holds -d '{"buyer":"ana"}'
curl -X POST localhost:3000/seats/A1/holds/<holdId>/confirm -d '{"buyer":"ana"}'
curl localhost:3000/seats/A1
```

On this branch, `pnpm test` reports the failing S3 regression test, and `sh formal/verify.sh formal/tla` shows TLC
reporting `Invariant PaymentKeepsSeat is violated`. `pnpm verify` runs the typecheck, the tests, and every formal
check; it stops at the failing test here. The formal checks need Java 17 or newer and elan (for Lean). See
[`AGENTS.md`](AGENTS.md).

## What is not verified

- TLC and Alloy check only within their bounds. A bug that needs 3 buyers or 2 crashes would not show up.
- The model is written by hand. Nothing checks mechanically that `src/booking.ts` matches it. The model-to-code map
  in [`formal/README.md`](formal/README.md) and the regression tests are the link.
- The store is in memory. A real deployment needs a durable database with an atomic compare-and-set.
- The model has one server instance, and buyers are not authenticated.

The diagrams are SVG files in [`docs/images`](docs/images).
