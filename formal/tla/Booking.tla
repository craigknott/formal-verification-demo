---- MODULE Booking ----
EXTENDS Naturals, FiniteSets

CONSTANTS Buyers, MaxHolds, MaxConfirms, MaxCrashes, NoHold

HoldIds == Buyers \X (1..MaxHolds)
Slots == Buyers \X (1..MaxConfirms)
Outcomes == {"charged", "declined"}

Owner(h) == h[1]

Available == [status |-> "available", hold |-> NoHold]
Held(h) == [status |-> "held", hold |-> h]
Sold(h) == [status |-> "sold", hold |-> h]
SeatStates == {Available} \cup {Held(h) : h \in HoldIds} \cup {Sold(h) : h \in HoldIds}
Reads == [rec : SeatStates, fresh : BOOLEAN]
NoRead == [rec |-> Available, fresh |-> FALSE]

VARIABLES seat, expired, gw, charges, net, issued,
          holdsUsed, myHold, hpc, hread,
          confirmsUsed, pc, hold, rd, crashes

vars == <<seat, expired, gw, charges, net, issued,
          holdsUsed, myHold, hpc, hread,
          confirmsUsed, pc, hold, rd, crashes>>

TypeOK ==
  /\ seat \in SeatStates
  /\ expired \subseteq HoldIds
  /\ gw \in [HoldIds -> {"none"} \cup Outcomes]
  /\ charges \in [HoldIds -> 0..MaxConfirms]
  /\ net \subseteq HoldIds
  /\ issued \subseteq Buyers
  /\ holdsUsed \in [Buyers -> 0..MaxHolds]
  /\ myHold \in [Buyers -> HoldIds \cup {NoHold}]
  /\ hpc \in [Buyers -> {"idle", "read", "write"}]
  /\ hread \in [Buyers -> Reads]
  /\ confirmsUsed \in [Buyers -> 0..MaxConfirms]
  /\ pc \in [Slots -> {"idle", "read", "check", "await", "write", "done", "dead"}]
  /\ hold \in [Slots -> HoldIds \cup {NoHold}]
  /\ rd \in [Slots -> Reads]
  /\ crashes \in 0..MaxCrashes

Init ==
  /\ seat = Available
  /\ expired = {}
  /\ gw = [h \in HoldIds |-> "none"]
  /\ charges = [h \in HoldIds |-> 0]
  /\ net = {}
  /\ issued = {}
  /\ holdsUsed = [b \in Buyers |-> 0]
  /\ myHold = [b \in Buyers |-> NoHold]
  /\ hpc = [b \in Buyers |-> "idle"]
  /\ hread = [b \in Buyers |-> NoRead]
  /\ confirmsUsed = [b \in Buyers |-> 0]
  /\ pc = [s \in Slots |-> "idle"]
  /\ hold = [s \in Slots |-> NoHold]
  /\ rd = [s \in Slots |-> NoRead]
  /\ crashes = 0

Snapshot == [rec |-> seat, fresh |-> TRUE]

Stale(reads) == [k \in DOMAIN reads |-> [reads[k] EXCEPT !.fresh = FALSE]]

Busy(s) == pc[s] \in {"read", "check", "await", "write"}

Free(rec) == rec.status = "available" \/ (rec.status = "held" /\ rec.hold \in expired)

StartHold(b) ==
  /\ hpc[b] = "idle"
  /\ holdsUsed[b] < MaxHolds
  /\ b \notin issued
  /\ \A s \in Slots : s[1] = b => ~Busy(s)
  /\ hpc' = [hpc EXCEPT ![b] = "read"]
  /\ holdsUsed' = [holdsUsed EXCEPT ![b] = @ + 1]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, myHold, hread,
                 confirmsUsed, pc, hold, rd, crashes>>

HoldRead(b) ==
  /\ hpc[b] = "read"
  /\ hread' = [hread EXCEPT ![b] = Snapshot]
  /\ hpc' = [hpc EXCEPT ![b] = "write"]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 confirmsUsed, pc, hold, rd, crashes>>

HoldWrite(b) ==
  /\ hpc[b] = "write"
  /\ IF Free(hread[b].rec) /\ hread[b].fresh
       THEN /\ seat' = Held(<<b, holdsUsed[b]>>)
            /\ myHold' = [myHold EXCEPT ![b] = <<b, holdsUsed[b]>>]
            /\ hread' = [Stale(hread) EXCEPT ![b] = NoRead]
            /\ rd' = Stale(rd)
       ELSE /\ hread' = [hread EXCEPT ![b] = NoRead]
            /\ UNCHANGED <<seat, myHold, rd>>
  /\ hpc' = [hpc EXCEPT ![b] = "idle"]
  /\ UNCHANGED <<expired, gw, charges, net, issued, holdsUsed,
                 confirmsUsed, pc, hold, crashes>>

StartConfirm(b) ==
  LET s == <<b, confirmsUsed[b] + 1>> IN
  /\ confirmsUsed[b] < MaxConfirms
  /\ myHold[b] /= NoHold
  /\ b \notin issued
  /\ hpc[b] = "idle"
  /\ pc' = [pc EXCEPT ![s] = "read"]
  /\ hold' = [hold EXCEPT ![s] = myHold[b]]
  /\ confirmsUsed' = [confirmsUsed EXCEPT ![b] = @ + 1]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, rd, crashes>>

ConfirmRead(s) ==
  /\ pc[s] = "read"
  /\ rd' = [rd EXCEPT ![s] = Snapshot]
  /\ pc' = [pc EXCEPT ![s] = "check"]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, hold, crashes>>

Finish(s) ==
  /\ pc' = [pc EXCEPT ![s] = "done"]
  /\ hold' = [hold EXCEPT ![s] = NoHold]
  /\ rd' = [rd EXCEPT ![s] = NoRead]

ConfirmCheck(s) ==
  LET r == rd[s].rec
      h == hold[s]
  IN
  /\ pc[s] = "check"
  /\ IF r.status = "sold"
       THEN /\ issued' = IF r.hold = h THEN issued \cup {s[1]} ELSE issued
            /\ Finish(s)
            /\ UNCHANGED net
       ELSE IF r.status = "held" /\ r.hold = h /\ h \notin expired
              THEN /\ net' = net \cup {h}
                   /\ pc' = [pc EXCEPT ![s] = "await"]
                   /\ rd' = [rd EXCEPT ![s].rec = Available]
                   /\ UNCHANGED <<issued, hold>>
              ELSE /\ Finish(s)
                   /\ UNCHANGED <<net, issued>>
  /\ UNCHANGED <<seat, expired, gw, charges, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, crashes>>

ConfirmReceive(s) ==
  /\ pc[s] = "await"
  /\ gw[hold[s]] /= "none"
  /\ IF gw[hold[s]] = "charged"
       THEN /\ pc' = [pc EXCEPT ![s] = "write"]
            /\ UNCHANGED <<hold, rd>>
       ELSE Finish(s)
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, crashes>>

ConfirmTimeout(s) ==
  /\ pc[s] = "await"
  /\ Finish(s)
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, crashes>>

ConfirmWrite(s) ==
  /\ pc[s] = "write"
  /\ IF rd[s].fresh
       THEN /\ seat' = Sold(hold[s])
            /\ issued' = issued \cup {s[1]}
            /\ hread' = Stale(hread)
            /\ rd' = [Stale(rd) EXCEPT ![s] = NoRead]
       ELSE /\ rd' = [rd EXCEPT ![s] = NoRead]
            /\ UNCHANGED <<seat, issued, hread>>
  /\ pc' = [pc EXCEPT ![s] = "done"]
  /\ hold' = [hold EXCEPT ![s] = NoHold]
  /\ UNCHANGED <<expired, gw, charges, net, holdsUsed, myHold,
                 hpc, confirmsUsed, crashes>>

Gateway(h) ==
  /\ h \in net
  /\ net' = net \ {h}
  /\ IF gw[h] = "none"
       THEN \E o \in Outcomes :
              /\ gw' = [gw EXCEPT ![h] = o]
              /\ charges' = [charges EXCEPT ![h] = @ + (IF o = "charged" THEN 1 ELSE 0)]
       ELSE UNCHANGED <<gw, charges>>
  /\ UNCHANGED <<seat, expired, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, crashes>>

Expire ==
  /\ seat.status = "held"
  /\ seat.hold \notin expired
  /\ expired' = expired \cup {seat.hold}
  /\ UNCHANGED <<seat, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, crashes>>

Crash ==
  /\ crashes < MaxCrashes
  /\ crashes' = crashes + 1
  /\ pc' = [s \in Slots |-> IF Busy(s) THEN "dead" ELSE pc[s]]
  /\ hold' = [s \in Slots |-> IF Busy(s) THEN NoHold ELSE hold[s]]
  /\ rd' = [s \in Slots |-> NoRead]
  /\ hpc' = [b \in Buyers |-> "idle"]
  /\ hread' = [b \in Buyers |-> NoRead]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 confirmsUsed>>

Quiescent ==
  /\ \A s \in Slots : ~Busy(s)
  /\ \A b \in Buyers : hpc[b] = "idle"
  /\ net = {}

Next ==
  \/ \E b \in Buyers : StartHold(b) \/ HoldRead(b) \/ HoldWrite(b) \/ StartConfirm(b)
  \/ \E s \in Slots : \/ ConfirmRead(s) \/ ConfirmCheck(s) \/ ConfirmReceive(s)
                      \/ ConfirmTimeout(s) \/ ConfirmWrite(s)
  \/ \E h \in HoldIds : Gateway(h)
  \/ Expire
  \/ Crash
  \/ (Quiescent /\ UNCHANGED vars)

Fairness ==
  /\ \A b \in Buyers : WF_vars(HoldRead(b)) /\ WF_vars(HoldWrite(b))
  /\ \A s \in Slots : /\ WF_vars(ConfirmRead(s)) /\ WF_vars(ConfirmCheck(s))
                      /\ WF_vars(ConfirmReceive(s)) /\ WF_vars(ConfirmWrite(s))
  /\ \A h \in HoldIds : WF_vars(Gateway(h))

Spec == Init /\ [][Next]_vars /\ Fairness

SoldTo == IF seat.status = "sold" THEN {Owner(seat.hold)} ELSE {}

NoDoubleSale == Cardinality(issued \cup SoldTo) <= 1

ChargedOnce == \A h \in HoldIds : charges[h] <= 1

PaymentKeepsSeat == \A h \in HoldIds : gw[h] = "charged" => seat.hold = h

ConfirmReturns == \A s \in Slots : Busy(s) ~> pc[s] \in {"done", "dead"}

ChargeFulfilled == \A h \in HoldIds : gw[h] = "charged" ~> seat = Sold(h)

NoTicketIssued == issued = {}

NoTakeover == \A h \in expired : seat.hold \in {h, NoHold} \/ Owner(seat.hold) = Owner(h)

NoConcurrentCharge ==
  \A b \in Buyers : ~(/\ pc[<<b, 1>>] = "await"
                      /\ pc[<<b, 2>>] = "await"
                      /\ hold[<<b, 1>>] = hold[<<b, 2>>])
====
