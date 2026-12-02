export type Role = "admin" | "box-office" | "scanner";

export type Permission = "manage" | "refund" | "scan";

export const rolePermissions: Readonly<Record<Role, readonly Permission[]>> = {
  admin: ["manage", "refund", "scan"],
  "box-office": ["refund", "scan"],
  scanner: ["scan"],
};

export type Membership = {
  readonly userId: string;
  readonly orgId: string;
  readonly role: Role;
  readonly revoked: boolean;
};

export type EventRecord = {
  readonly id: string;
  readonly orgId: string;
  readonly startsAt: number;
};

export type TicketRecord = {
  readonly id: string;
  readonly eventId: string;
  readonly purchaserId: string;
  readonly holderId: string;
};

export type Directory = {
  readonly memberships: readonly Membership[];
  readonly events: ReadonlyMap<string, EventRecord>;
};

export function canRefund(
  directory: Directory,
  actorId: string,
  ticket: TicketRecord,
  now: number,
): boolean {
  const event = directory.events.get(ticket.eventId);
  if (event === undefined) {
    return false;
  }
  const isRefundStaff = directory.memberships.some(
    (membership) =>
      membership.userId === actorId &&
      membership.orgId === event.orgId &&
      !membership.revoked &&
      rolePermissions[membership.role].includes("refund"),
  );
  if (isRefundStaff) {
    return true;
  }
  return ticket.holderId === actorId && now < event.startsAt;
}
