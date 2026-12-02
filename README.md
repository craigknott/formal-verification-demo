<img src="assets/icon.svg" width="64" height="64" alt="">

# formal-verification-demo

`seatlock` is a small ticket-booking service: a buyer holds a seat for a minute, then confirms and pays. This
repository uses it to show formal verification on a real codebase, with all three tools the
`formal-verification` skill supports:

| Tool | What it checks here |
| --- | --- |
| TLA+ (TLC) | Every interleaving of holds, confirms, hold expiry, client retries, slow gateways, and a server crash. |
| Alloy | Every small shape of orgs, staff roles, events, and tickets, against the refund rules. |
| Lean | The payment split adds up and stays fair, proved for every input. |

## The story in the commits

1. **Add seatlock booking service.** A plausible first version. Holds and the final sale use a version-checked
   write, and the hold id is the payment idempotency key. All unit, HTTP, and property-based tests pass.
2. **Hide hold ids from the public seat view.** A security fix found by an automated review: `GET /seats/:id`
   returned the hold id, which is all a caller needs to confirm that hold.
3. **Add formal models.** The properties were confirmed before any model was written. TLC finds, in about a second,
   that a buyer can pay and get no seat: the hold expires while the gateway works, and another buyer takes it. A
   second trace loses a payment after a gateway timeout. A regression test replays the first trace on the real code
   and fails. `pnpm verify` fails at this commit.
4. **Fix the confirm flow.** Confirm moves the seat to `paying` before it charges, retries the charge with the same
   key until the gateway answers, and recovery settles any `paying` seat after a crash. The model is updated in the
   same commit, and every check passes. Planted bugs (mutants) show that each check can fail.

`formal/README.md` has the confirmed properties, the bounds, the model-to-code map, every result, and what stays
unverified.

## Run it

```sh
pnpm install
pnpm verify
pnpm start
curl -X POST localhost:3000/seats/A1/holds -d '{"buyer":"ana"}'
curl -X POST localhost:3000/seats/A1/holds/<holdId>/confirm -d '{"buyer":"ana"}'
curl localhost:3000/seats/A1
```

`pnpm verify` needs Java 17 or newer and elan (for Lean). See `AGENTS.md`.
