<img src="assets/icon.svg" width="64" height="64" alt="">

# formal-verification-demo

`seatlock` is a small ticket-booking service: buyers hold a seat for a minute, then confirm and pay. This repository
uses it to demonstrate formal verification of a real codebase.

```sh
pnpm install
pnpm start
curl -X POST localhost:3000/seats/A1/holds -d '{"buyer":"ana"}'
curl -X POST localhost:3000/seats/A1/holds/<holdId>/confirm -d '{"buyer":"ana"}'
curl localhost:3000/seats/A1
```

See `AGENTS.md` for the layout and the verify command.
