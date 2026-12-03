---- MODULE Booking ----
EXTENDS Naturals, FiniteSets

CONSTANTS Buyers, MaxHolds, MaxConfirms, MaxCrashes, NoHold

HoldIds == Buyers \X (1..MaxHolds)
ClientSlots == Buyers \X (1..MaxConfirms)
Recovery == <<NoHold, 0>>
Slots == ClientSlots \cup {Recovery}
Outcomes == {"charged", "declined"}

Owner(h) == h[1]

Available == [status |-> "available", hold |-> NoHold]
Held(h) == [status |-> "held", hold |-> h]
Paying(h) == [status |-> "paying", hold |-> h]
Sold(h) == [status |-> "sold", hold |-> h]
SeatStates == {Available} \cup {Held(h) : h \in HoldIds} \cup {Paying(h) : h \in HoldIds}
                \cup {Sold(h) : h \in HoldIds}
Reads == [rec : SeatStates, fresh : BOOLEAN]
NoRead == [rec |-> Available, fresh |-> FALSE]
Pcs == {"idle", "recover", "read", "check", "charge", "await", "settle", "reread", "done", "dead"}

VARIABLES seat, expired, gw, charges, net, issued,
          holdsUsed, myHold, hpc, hread,
          confirmsUsed, pc, hold, rd, out, up, crashes

vars == <<seat, expired, gw, charges, net, issued,
          holdsUsed, myHold, hpc, hread,
          confirmsUsed, pc, hold, rd, out, up, crashes>>

TypeOK ==
  /\ seat \in SeatStates
  /\ expired \subseteq HoldIds
  /\ gw \in [HoldIds -> {"none"} \cup Outcomes]
  /\ charges \in [HoldIds -> 0..(MaxConfirms + 1)]
  /\ net \subseteq HoldIds
  /\ issued \subseteq Buyers
  /\ holdsUsed \in [Buyers -> 0..MaxHolds]
  /\ myHold \in [Buyers -> HoldIds \cup {NoHold}]
  /\ hpc \in [Buyers -> {"idle", "read", "write"}]
  /\ hread \in [Buyers -> Reads]
  /\ confirmsUsed \in [Buyers -> 0..MaxConfirms]
  /\ pc \in [Slots -> Pcs]
  /\ hold \in [Slots -> HoldIds \cup {NoHold}]
  /\ rd \in [Slots -> Reads]
  /\ out \in [Slots -> {"none"} \cup Outcomes]
  /\ up \in BOOLEAN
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
  /\ out = [s \in Slots |-> "none"]
  /\ up = TRUE
  /\ crashes = 0

Snapshot == [rec |-> seat, fresh |-> TRUE]

Stale(reads) == [k \in DOMAIN reads |-> [reads[k] EXCEPT !.fresh = FALSE]]

Busy(s) == pc[s] \in {"recover", "read", "check", "charge", "await", "settle", "reread"}

Free(rec) == rec.status = "available" \/ (rec.status = "held" /\ rec.hold \in expired)

Issue(s) == IF s \in ClientSlots THEN issued \cup {s[1]} ELSE issued

Finish(s) ==
  /\ pc' = [pc EXCEPT ![s] = "done"]
  /\ hold' = [hold EXCEPT ![s] = NoHold]
  /\ rd' = [rd EXCEPT ![s] = NoRead]
  /\ out' = [out EXCEPT ![s] = "none"]

StartHold(b) ==
  /\ up
  /\ hpc[b] = "idle"
  /\ holdsUsed[b] < MaxHolds
  /\ b \notin issued
  /\ \A s \in ClientSlots : s[1] = b => ~Busy(s)
  /\ hpc' = [hpc EXCEPT ![b] = "read"]
  /\ holdsUsed' = [holdsUsed EXCEPT ![b] = @ + 1]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, myHold, hread,
                 confirmsUsed, pc, hold, rd, out, up, crashes>>

HoldRead(b) ==
  /\ hpc[b] = "read"
  /\ hread' = [hread EXCEPT ![b] = Snapshot]
  /\ hpc' = [hpc EXCEPT ![b] = "write"]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 confirmsUsed, pc, hold, rd, out, up, crashes>>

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
                 confirmsUsed, pc, hold, out, up, crashes>>

StartConfirm(b) ==
  LET s == <<b, confirmsUsed[b] + 1>> IN
  /\ up
  /\ confirmsUsed[b] < MaxConfirms
  /\ myHold[b] /= NoHold
  /\ b \notin issued
  /\ hpc[b] = "idle"
  /\ pc' = [pc EXCEPT ![s] = "read"]
  /\ hold' = [hold EXCEPT ![s] = myHold[b]]
  /\ confirmsUsed' = [confirmsUsed EXCEPT ![b] = @ + 1]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, rd, out, up, crashes>>

ConfirmRead(s) ==
  /\ pc[s] = "read"
  /\ rd' = [rd EXCEPT ![s] = Snapshot]
  /\ pc' = [pc EXCEPT ![s] = "check"]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, hold, out, up, crashes>>

ConfirmCheck(s) ==
  LET r == rd[s].rec
      h == hold[s]
  IN
  /\ pc[s] = "check"
  /\ IF r.status = "sold"
       THEN /\ issued' = IF r.hold = h THEN Issue(s) ELSE issued
            /\ Finish(s)
            /\ UNCHANGED <<seat, hread>>
       ELSE IF r.status = "paying" /\ r.hold = h
              THEN /\ pc' = [pc EXCEPT ![s] = "charge"]
                   /\ rd' = [rd EXCEPT ![s].rec = Available]
                   /\ UNCHANGED <<seat, issued, hread, hold, out>>
              ELSE IF r.status = "held" /\ r.hold = h /\ h \notin expired /\ rd[s].fresh
                     THEN /\ seat' = Paying(h)
                          /\ pc' = [pc EXCEPT ![s] = "charge"]
                          /\ hread' = Stale(hread)
                          /\ rd' = [Stale(rd) EXCEPT ![s] = [rec |-> Available, fresh |-> TRUE]]
                          /\ UNCHANGED <<issued, hold, out>>
                     ELSE /\ Finish(s)
                          /\ UNCHANGED <<seat, issued, hread>>
  /\ UNCHANGED <<expired, gw, charges, net, holdsUsed, myHold,
                 hpc, confirmsUsed, up, crashes>>

ConfirmCharge(s) ==
  /\ pc[s] = "charge"
  /\ net' = net \cup {hold[s]}
  /\ pc' = [pc EXCEPT ![s] = "await"]
  /\ UNCHANGED <<seat, expired, gw, charges, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, hold, rd, out, up, crashes>>

ConfirmResend(s) ==
  /\ pc[s] = "await"
  /\ hold[s] \notin net
  /\ net' = net \cup {hold[s]}
  /\ UNCHANGED <<seat, expired, gw, charges, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, out, up, crashes>>

ConfirmReceive(s) ==
  /\ pc[s] = "await"
  /\ gw[hold[s]] /= "none"
  /\ out' = [out EXCEPT ![s] = gw[hold[s]]]
  /\ pc' = [pc EXCEPT ![s] = "settle"]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, hold, rd, up, crashes>>

ConfirmSettle(s) ==
  /\ pc[s] = "settle"
  /\ IF rd[s].fresh
       THEN /\ seat' = IF out[s] = "charged" THEN Sold(hold[s]) ELSE Available
            /\ issued' = IF out[s] = "charged" THEN Issue(s) ELSE issued
            /\ hread' = Stale(hread)
            /\ pc' = [pc EXCEPT ![s] = "done"]
            /\ hold' = [hold EXCEPT ![s] = NoHold]
            /\ rd' = [Stale(rd) EXCEPT ![s] = NoRead]
            /\ out' = [out EXCEPT ![s] = "none"]
       ELSE /\ pc' = [pc EXCEPT ![s] = "reread"]
            /\ UNCHANGED <<seat, issued, hread, hold, rd, out>>
  /\ UNCHANGED <<expired, gw, charges, net, holdsUsed, myHold,
                 hpc, confirmsUsed, up, crashes>>

ConfirmReread(s) ==
  /\ pc[s] = "reread"
  /\ issued' = IF seat = Sold(hold[s]) THEN Issue(s) ELSE issued
  /\ Finish(s)
  /\ UNCHANGED <<seat, expired, gw, charges, net, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, up, crashes>>

RecoverRead ==
  /\ pc[Recovery] = "recover"
  /\ IF seat.status = "paying"
       THEN /\ pc' = [pc EXCEPT ![Recovery] = "charge"]
            /\ hold' = [hold EXCEPT ![Recovery] = seat.hold]
            /\ rd' = [rd EXCEPT ![Recovery] = [rec |-> Available, fresh |-> TRUE]]
       ELSE /\ pc' = [pc EXCEPT ![Recovery] = "done"]
            /\ UNCHANGED <<hold, rd>>
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, out, up, crashes>>

RecoverDone ==
  /\ pc[Recovery] = "done"
  /\ ~up
  /\ up' = TRUE
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, out, crashes>>

Gateway(h) ==
  /\ h \in net
  /\ net' = net \ {h}
  /\ IF gw[h] = "none"
       THEN \E o \in Outcomes :
              /\ gw' = [gw EXCEPT ![h] = o]
              /\ charges' = [charges EXCEPT ![h] = @ + (IF o = "charged" THEN 1 ELSE 0)]
       ELSE UNCHANGED <<gw, charges>>
  /\ UNCHANGED <<seat, expired, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, out, up, crashes>>

Expire ==
  /\ seat.status = "held"
  /\ seat.hold \notin expired
  /\ expired' = expired \cup {seat.hold}
  /\ UNCHANGED <<seat, gw, charges, net, issued, holdsUsed, myHold,
                 hpc, hread, confirmsUsed, pc, hold, rd, out, up, crashes>>

Crash ==
  /\ crashes < MaxCrashes
  /\ crashes' = crashes + 1
  /\ up' = FALSE
  /\ pc' = [s \in Slots |-> IF s = Recovery THEN "recover"
                            ELSE IF Busy(s) THEN "dead" ELSE pc[s]]
  /\ hold' = [s \in Slots |-> IF Busy(s) THEN NoHold ELSE hold[s]]
  /\ rd' = [s \in Slots |-> NoRead]
  /\ out' = [s \in Slots |-> "none"]
  /\ hpc' = [b \in Buyers |-> "idle"]
  /\ hread' = [b \in Buyers |-> NoRead]
  /\ UNCHANGED <<seat, expired, gw, charges, net, issued, holdsUsed, myHold,
                 confirmsUsed>>

Quiescent ==
  /\ up
  /\ \A s \in Slots : ~Busy(s)
  /\ \A b \in Buyers : hpc[b] = "idle"
  /\ net = {}

SlotStep(s) ==
  \/ ConfirmRead(s) \/ ConfirmCheck(s) \/ ConfirmCharge(s)
  \/ ConfirmReceive(s) \/ ConfirmSettle(s) \/ ConfirmReread(s)

Next ==
  \/ \E b \in Buyers : StartHold(b) \/ HoldRead(b) \/ HoldWrite(b) \/ StartConfirm(b)
  \/ \E s \in Slots : SlotStep(s) \/ ConfirmResend(s)
  \/ RecoverRead
  \/ RecoverDone
  \/ \E h \in HoldIds : Gateway(h)
  \/ Expire
  \/ Crash
  \/ (Quiescent /\ UNCHANGED vars)

Fairness ==
  /\ \A b \in Buyers : WF_vars(HoldRead(b)) /\ WF_vars(HoldWrite(b))
  /\ \A s \in Slots : WF_vars(SlotStep(s))
  /\ WF_vars(RecoverRead)
  /\ WF_vars(RecoverDone)
  /\ \A h \in HoldIds : WF_vars(Gateway(h))

Spec == Init /\ [][Next]_vars /\ Fairness

SoldTo == IF seat.status = "sold" THEN {Owner(seat.hold)} ELSE {}

NoDoubleSale == Cardinality(issued \cup SoldTo) <= 1

ChargedOnce == \A h \in HoldIds : charges[h] <= 1

PaymentKeepsSeat == \A h \in HoldIds : gw[h] = "charged" => seat.hold = h

ConfirmReturns == []<>(\A s \in ClientSlots : ~Busy(s))

ChargeFulfilled == []<>(\A h \in HoldIds : gw[h] = "charged" => seat = Sold(h))

SlotsRunOnce ==
  [][\A s \in ClientSlots : /\ pc[s] /= "idle" => pc'[s] /= "idle"
                            /\ pc[s] \in {"done", "dead"} => pc'[s] = pc[s]]_vars

ChargesAreFinal == [][\A h \in HoldIds : gw[h] /= "none" => gw'[h] = gw[h]]_vars

SalesAreFinal == [][seat.status = "sold" => seat' = seat]_vars

NoTicketIssued == issued = {}

NoTakeover == \A h \in expired : seat.hold \in {h, NoHold} \/ Owner(seat.hold) = Owner(h)

NoConcurrentCharge ==
  \A b \in Buyers : ~(/\ pc[<<b, 1>>] = "await"
                      /\ pc[<<b, 2>>] = "await"
                      /\ hold[<<b, 1>>] = hold[<<b, 2>>])

NoRecoveredCharge == ~(pc[Recovery] = "settle" /\ out[Recovery] = "charged")
====
