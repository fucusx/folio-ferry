---------------------------- MODULE WriteReceipts ----------------------------
EXTENDS Naturals, FiniteSets

CONSTANT Fault
ASSUME Fault \in {"none", "omit-binding", "ignore-presence", "skip-current-auth",
                 "purge-live-job", "without-reconciliation", "leak-after-delete", "reuse-expired-key"}

VARIABLES now, authority, head, job, row, expired, reconciled, reply
state == <<now, authority, head, job, row, expired, reconciled>>
vars == <<state, reply>>

Methods == {"Publish", "Config"}
Actors == {"alice", "bob"}
Bindings == {"direct", "agent"}
Key(actor, binding, method, id) == [actor |-> actor, binding |-> binding, method |-> method, id |-> id]
Keys == {Key(a, b, m, i) : a \in Actors, b \in Bindings, m \in Methods, i \in 1..2}
NoKey == Key("none", "none", "none", 0)
Intent(v, present) == [expected |-> v, present |-> present, value |-> FALSE]
NoRow == [key |-> NoKey, payload |-> Intent(0, FALSE), committed |-> 0, expires |-> 0]
Reply(code, key, payload, result) == [code |-> code, key |-> key, payload |-> payload, result |-> result]
Quiet == Reply("None", NoKey, Intent(0, FALSE), "None")

Init ==
    /\ now = 0
    /\ authority = [delegated |-> TRUE, tombstone |-> FALSE, manage |-> TRUE]
    /\ head = 0 /\ job = "Absent" /\ row = NoRow /\ expired = FALSE /\ reconciled = FALSE
    /\ reply = Quiet

Permitted(k) == k \in Keys
    /\ (k.binding = "agent" => authority.delegated)
    /\ (authority.tombstone => authority.manage /\ k.binding = "direct")

SameKey(k) == k.actor = row.key.actor /\ k.method = row.key.method /\ k.id = row.key.id
    /\ (k.binding = row.key.binding \/ Fault = "omit-binding")
SameIntent(p) == p.expected = row.payload.expected /\ p.value = row.payload.value
    /\ (p.present = row.payload.present \/ Fault = "ignore-presence")
LiveReceipt == row # NoRow /\ (now < row.expires \/ job = "Pending")

Commit(k, p, send) ==
    /\ now <= 1 /\ head < 2
    /\ row = NoRow /\ Permitted(k) /\ ~authority.tombstone /\ p.expected = head
    \* Scope: making a new attempt at the same business intent, not unrelated writes.
    /\ ~expired \/ reconciled \/ Fault = "without-reconciliation"
    /\ k.id = (IF Fault = "reuse-expired-key" THEN 1 ELSE head + 1)
    /\ head' = head + 1 /\ job' = "Pending"
    /\ row' = [key |-> k, payload |-> p, committed |-> head + 1, expires |-> now + 1]
    /\ reply' = IF send THEN Reply("Committed", k, p, IF head = 0 THEN "r1" ELSE "r2") ELSE Quiet
    /\ reconciled' = FALSE
    /\ UNCHANGED <<now, authority, expired>>

ReportReceipt(k, p) ==
    /\ LiveReceipt /\ SameKey(k)
    /\ LET allowed == Permitted(k) \/ Fault = "skip-current-auth" IN
       reply' = IF ~allowed THEN Reply("Hidden", k, p, "None")
                ELSE IF ~SameIntent(p) THEN Reply("KeyReused", k, p, "None")
                ELSE Reply("Replay", k, p,
                     IF authority.tombstone /\ Fault # "leak-after-delete" THEN "StatusOnly"
                     ELSE IF row.committed = 1 THEN "r1" ELSE "r2")
    /\ UNCHANGED state

Tick ==
    /\ now < 2 /\ now' = now + 1 /\ reply' = Quiet
    /\ UNCHANGED <<authority, head, job, row, expired, reconciled>>

RevokeDelegation ==
    /\ authority.delegated
    /\ authority' = [authority EXCEPT !.delegated = FALSE] /\ reply' = Quiet
    /\ UNCHANGED <<now, head, job, row, expired, reconciled>>

DeleteTarget ==
    /\ head # 0 /\ ~authority.tombstone
    /\ authority' = [authority EXCEPT !.tombstone = TRUE] /\ reply' = Quiet
    /\ UNCHANGED <<now, head, job, row, expired, reconciled>>

SettleJob ==
    /\ job = "Pending" /\ job' = "Done" /\ reply' = Quiet
    /\ UNCHANGED <<now, authority, head, row, expired, reconciled>>

ExpireReceipt ==
    /\ row # NoRow /\ now >= row.expires
    /\ job = "Done" \/ Fault = "purge-live-job"
    /\ row' = NoRow /\ expired' = TRUE /\ reply' = Quiet
    /\ UNCHANGED <<now, authority, head, job, reconciled>>

\* The client checks the durable head, task and audit before making a new intent.
ReconcileAfterExpiry ==
    /\ expired /\ row = NoRow /\ head # 0 /\ job = "Done" /\ ~reconciled
    /\ reconciled' = TRUE /\ reply' = Quiet
    /\ UNCHANGED <<now, authority, head, job, row, expired>>

Next ==
    \/ Tick \/ RevokeDelegation \/ DeleteTarget \/ SettleJob \/ ExpireReceipt \/ ReconcileAfterExpiry
    \/ \E k \in Keys, present \in BOOLEAN :
          \/ \E send \in BOOLEAN : Commit(k, Intent(head, present), send)
          \/ ReportReceipt(k, Intent(row.payload.expected, present))

Spec == Init /\ [][Next]_vars

VersionAndLifetime ==
    /\ head \in 0..2 /\ now \in 0..2
    /\ row # NoRow => /\ row.committed = head /\ row.expires \in 1..2
                      /\ row.payload.expected + 1 = row.committed
    /\ job = "Pending" => row # NoRow

ReplayUsesExactContext ==
    [][reply'.code = "Replay" =>
       /\ LiveReceipt /\ Permitted(reply'.key)
       /\ reply'.key = row.key /\ reply'.payload = row.payload
       /\ IF authority.tombstone THEN reply'.result = "StatusOnly"
                              ELSE reply'.result = (IF row.committed = 1 THEN "r1" ELSE "r2")
       /\ UNCHANGED state]_vars

NoNewIntentWithoutReconcile == [][expired /\ head' > head => reconciled]_vars

\* Canonical ids 1 and 2 represent distinct initial and fresh request ids.
NewIntentUsesNewKey == [][expired /\ head' > head => row'.key.id # 1]_vars

NoReplayWhilePendingPastTTL ==
    [][~(job = "Pending" /\ row # NoRow /\ now >= row.expires /\ reply'.code = "Replay")]_vars
NoRedactedDeletedReplay == [][~(authority.tombstone /\ reply'.code = "Replay" /\ reply'.result = "StatusOnly")]_vars
NoNewIntentAfterReconcile == [](head < 2)
=============================================================================
