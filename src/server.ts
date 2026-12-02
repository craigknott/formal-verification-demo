import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { BookingService, ConfirmRejection, HoldRejection, Seat } from "./booking.ts";
import { GatewayTimeoutError } from "./payments.ts";

type Reply = { readonly status: number; readonly body: unknown };

const seatPath = /^\/seats\/([^/]+)$/;
const holdPath = /^\/seats\/([^/]+)\/holds$/;
const confirmPath = /^\/seats\/([^/]+)\/holds\/([^/]+)\/confirm$/;
const maxBodyBytes = 4096;

export function createBookingServer(service: BookingService): Server {
  return createServer((request, response) => {
    handle(service, request).then(
      (reply) => send(response, reply),
      (error: unknown) =>
        send(
          response,
          error instanceof GatewayTimeoutError
            ? { status: 504, body: { error: "payment-timeout" } }
            : { status: 500, body: { error: "internal" } },
        ),
    );
  });
}

async function handle(service: BookingService, request: IncomingMessage): Promise<Reply> {
  const path = new URL(request.url ?? "/", "http://localhost").pathname;

  const seat = match(seatPath, path);
  if (request.method === "GET" && seat !== undefined) {
    const [seatId] = seat;
    const found = await service.seat(seatId);
    return found === undefined
      ? { status: 404, body: { error: "unknown-seat" } }
      : { status: 200, body: publicView(found) };
  }

  const hold = match(holdPath, path);
  if (request.method === "POST" && hold !== undefined) {
    const [seatId] = hold;
    const buyer = await readBuyer(request);
    if (buyer === undefined) {
      return { status: 400, body: { error: "buyer-required" } };
    }
    const result = await service.hold(seatId, buyer);
    return result.ok
      ? { status: 201, body: result }
      : { status: statusFor(result.reason), body: { error: result.reason } };
  }

  const confirm = match(confirmPath, path);
  if (request.method === "POST" && confirm !== undefined) {
    const [seatId, holdId] = confirm;
    const buyer = await readBuyer(request);
    if (buyer === undefined || holdId === undefined) {
      return { status: 400, body: { error: "buyer-required" } };
    }
    const result = await service.confirm(seatId, holdId, buyer);
    return result.ok
      ? { status: 200, body: result.ticket }
      : { status: statusFor(result.reason), body: { error: result.reason } };
  }

  return { status: 404, body: { error: "not-found" } };
}

function match(pattern: RegExp, path: string): [string, ...string[]] | undefined {
  const found = pattern.exec(path);
  if (found === null || found[1] === undefined) {
    return undefined;
  }
  return [decodeURIComponent(found[1]), ...found.slice(2).map((part) => decodeURIComponent(part ?? ""))];
}

function publicView(seat: Seat): { status: Seat["status"]; expiresAt?: number } {
  return seat.status === "held"
    ? { status: seat.status, expiresAt: seat.expiresAt }
    : { status: seat.status };
}

function statusFor(reason: HoldRejection | ConfirmRejection): number {
  switch (reason) {
    case "unknown-seat":
      return 404;
    case "payment-declined":
      return 402;
    default:
      return 409;
  }
}

async function readBuyer(request: IncomingMessage): Promise<string | undefined> {
  request.setEncoding("utf8");
  let raw = "";
  for await (const chunk of request) {
    raw += chunk;
    if (raw.length > maxBodyBytes) {
      return undefined;
    }
  }
  try {
    const parsed: unknown = JSON.parse(raw);
    if (typeof parsed === "object" && parsed !== null && "buyer" in parsed) {
      const { buyer } = parsed;
      return typeof buyer === "string" && buyer.length > 0 ? buyer : undefined;
    }
    return undefined;
  } catch {
    return undefined;
  }
}

function send(response: ServerResponse, reply: Reply): void {
  response.writeHead(reply.status, { "content-type": "application/json" });
  response.end(JSON.stringify(reply.body));
}
