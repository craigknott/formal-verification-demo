import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { canRefund, type Directory, type TicketRecord } from "../src/access.ts";

const directory: Directory = {
  memberships: [
    { userId: "alice", orgId: "acme", role: "admin", revoked: false },
    { userId: "bob", orgId: "acme", role: "box-office", revoked: false },
    { userId: "carol", orgId: "acme", role: "scanner", revoked: false },
    { userId: "dave", orgId: "acme", role: "admin", revoked: true },
    { userId: "erin", orgId: "globex", role: "admin", revoked: false },
  ],
  events: new Map([
    ["launch", { id: "launch", orgId: "acme", startsAt: 1_000 }],
    ["gala", { id: "gala", orgId: "globex", startsAt: 1_000 }],
  ]),
};

const transferred: TicketRecord = {
  id: "t1",
  eventId: "launch",
  purchaserId: "pat",
  holderId: "quinn",
};

describe("canRefund", () => {
  test("admins and box office of the host org can refund", () => {
    assert.equal(canRefund(directory, "alice", transferred, 5_000), true);
    assert.equal(canRefund(directory, "bob", transferred, 5_000), true);
  });

  test("scanners and revoked staff cannot refund", () => {
    assert.equal(canRefund(directory, "carol", transferred, 0), false);
    assert.equal(canRefund(directory, "dave", transferred, 0), false);
  });

  test("staff of another org cannot refund", () => {
    assert.equal(canRefund(directory, "erin", transferred, 0), false);
  });

  test("the holder can refund only before the event starts", () => {
    assert.equal(canRefund(directory, "quinn", transferred, 999), true);
    assert.equal(canRefund(directory, "quinn", transferred, 1_000), false);
  });

  test("the original purchaser cannot refund a ticket they transferred", () => {
    assert.equal(canRefund(directory, "pat", transferred, 0), false);
  });

  test("a ticket for an unknown event cannot be refunded", () => {
    assert.equal(canRefund(directory, "alice", { ...transferred, eventId: "ghost" }, 0), false);
  });
});
