module Access

sig User {}

sig Org {}

abstract sig Permission {}
one sig Manage, Refund, Scan extends Permission {}

abstract sig Role { grants: set Permission }
one sig Admin, BoxOffice, Scanner extends Role {}

fact RolePermissions {
  Admin.grants = Manage + Refund + Scan
  BoxOffice.grants = Refund + Scan
  Scanner.grants = Scan
}

sig Membership {
  user: one User,
  org: one Org,
  role: one Role
}

sig Revoked in Membership {}

sig Event { host: one Org }

sig Started in Event {}

sig Ticket {
  event: one Event,
  purchaser: one User,
  holder: one User
}

pred refundStaff[u: User, t: Ticket] {
  some m: Membership - Revoked | m.user = u and m.org = t.event.host and Refund in m.role.grants
}

pred canRefund[u: User, t: Ticket] {
  refundStaff[u, t] or (t.holder = u and t.event not in Started)
}

pred activeMember[u: User, o: Org] {
  some m: Membership - Revoked | m.user = u and m.org = o
}

assert StaffStayInTheirOrg {
  all u: User, t: Ticket | (canRefund[u, t] and u != t.holder) implies activeMember[u, t.event.host]
}

assert BuyersRefundOnlyOwnUnstartedTickets {
  all u: User, t: Ticket | (canRefund[u, t] and not activeMember[u, t.event.host]) implies (u = t.holder and t.event not in Started)
}

pred staffRefundsAnotherBuyersTicket {
  some u: User, t: Ticket | canRefund[u, t] and u != t.holder and u != t.purchaser
}

pred holderRefundsTransferredTicket {
  some u: User, t: Ticket | canRefund[u, t] and not activeMember[u, t.event.host] and t.purchaser != u
}

pred hostMemberWhoCannotRefund {
  some u: User, t: Ticket | activeMember[u, t.event.host] and not canRefund[u, t]
}

check StaffStayInTheirOrg for 3 expect 0
check BuyersRefundOnlyOwnUnstartedTickets for 3 expect 0
run staffRefundsAnotherBuyersTicket for 3 expect 1
run holderRefundsTransferredTicket for 3 expect 1
run hostMemberWhoCannotRefund for 3 expect 1
