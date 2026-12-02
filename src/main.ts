import { BookingService } from "./booking.ts";
import { systemClock } from "./clock.ts";
import { FakeGateway } from "./payments.ts";
import { createBookingServer } from "./server.ts";
import { MemoryStore } from "./store.ts";

const service = new BookingService({
  store: new MemoryStore(),
  gateway: new FakeGateway({
    latencyMs: 300,
    decide: (request) => (request.buyer.startsWith("declined") ? "declined" : "charged"),
  }),
  clock: systemClock,
  holdTtlMs: 60_000,
  priceCents: 4_500,
  chargeTimeoutMs: 2_000,
});

for (const seatId of ["A1", "A2", "A3", "B1", "B2", "B3"]) {
  await service.addSeat(seatId);
}

await service.recover();

const port = Number(process.env.PORT ?? 3000);
createBookingServer(service).listen(port, () => {
  console.log(`seatlock listening on http://localhost:${port}`);
});
