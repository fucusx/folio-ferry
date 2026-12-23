---------------------------- MODULE MigrationReads ----------------------------
EXTENDS Naturals, Sequences

CONSTANTS Scenario, Fault
VARIABLES db, grants, readable, now, client, poll, scan
vars == <<db, grants, readable, now, client, poll, scan>>
O == INSTANCE MigrationReadProjection

\* A committed adapter supplies canonical job routing, immutable sequence IDs,
\* and atomic read windows. These two read fixtures are independent of the
\* writer's full migration state machine; see Migration for commit and repair.
Jobs == {"kb-job", "memory-job"}
Target(id) == IF id = "kb-job" THEN "kb" ELSE "deployment"
Role(id) == IF id = "kb-job" THEN "kb-admin" ELSE "config-admin"
OtherRole(id) == IF id = "kb-job" THEN "config-admin" ELSE "kb-admin"
Grant(id, actor) == <<actor, O!ManagePermission(Target(id)), Target(id)>>
DbJob == IF Scenario \in {"Deployment", "PrivateFailures"} THEN "memory-job" ELSE "kb-job"
FailureScenario == Scenario \in {"Failures", "PrivateFailures"}
None == [absent |-> TRUE]
Denied == [denied |-> TRUE]
InvalidContinuation == [clientRejected |-> TRUE]
Limit == 1
Event(n, terminal) == [seq |-> n, kind |-> IF terminal THEN "STATE_CHANGED" ELSE "PROGRESS",
                        version |-> IF terminal THEN 2 ELSE 1]
FirstLog == <<Event(1, FALSE)>>
Failure(item) == [item |-> item, state |-> "open", mode |-> "RETRY_ITEM"]
PrivateJob(id) == Target(id) = "deployment"
ItemRef(id, n) == IF PrivateJob(id) THEN <<"fact-a", "fact-b", "fact-c", "fact-d">>[n]
                  ELSE <<"doc-a", "doc-b", "doc-c", "doc-d">>[n]
FirstFailures(id) == [i \in 1..3 |-> Failure(ItemRef(id, i))]
Closure(item) == {item, "attachment", "source", "transitive-source"}
ReadResources == UNION {Closure(ItemRef(DbJob, i)) : i \in 1..4}
\* Only the selected fixture has a mutable store. The other job's fixed rows
\* make a changed target a distinct request, even when numeric bounds match.
FailureRows(id) == IF id = DbJob THEN db.failures ELSE FirstFailures(id)

Latest == Len(db.log)
Floor == IF Latest > 2 THEN Latest - 2 ELSE 0
CurrentRead(id, actor) == O!CanObserve(grants, actor, Target(id))
EventAllowed(id, actor) == CurrentRead(id, actor) \/
    (Fault = "wrong-event-target" /\ Target(id) = "deployment" /\ CurrentRead("kb-job", actor))
Snapshot(id, actor) == IF CurrentRead(id, actor) THEN [lastEventSeq |-> Latest] ELSE Denied
Window(after) == O!EventWindow(db.log, db.terminal, Floor, after, Limit)
Ready(after) == after # Latest \/ db.terminal

Init ==
    /\ db = [log |-> FirstLog, terminal |-> FALSE, failures |-> FirstFailures(DbJob)]
    /\ grants = {Grant(id, Role(id)) : id \in Jobs}
    /\ readable = ReadResources /\ now = 0
    /\ client = [snapshot |-> None, confirmed |-> 0, latestSeen |-> 0, calls |-> 0, reset |-> FALSE]
    /\ poll = [phase |-> "idle"] /\ scan = [phase |-> "idle"]

\* The bounded wait uses one logical tick (the min of request wait and remaining
\* call deadline), not a claim about timer accuracy or notifier reliability. An
\* event visible before registration is recovered by the post-registration read;
\* a commit after registration updates the observed log sequence used to wake.
GetSnapshot(id, actor) ==
    /\ poll.phase = "idle" /\ client.snapshot = None
    /\ LET reply == Snapshot(id, actor) IN
       client' = [client EXCEPT !.snapshot = reply,
          !.confirmed = IF reply = Denied THEN @ ELSE reply.lastEventSeq,
          !.latestSeen = IF reply = Denied THEN @ ELSE reply.lastEventSeq]
    /\ UNCHANGED <<db, grants, readable, now, poll, scan>>

StartPoll(id, actor, position, wait) ==
    /\ poll.phase = "idle" /\ client.calls < 2
    /\ id = DbJob
    /\ client.snapshot # None
    /\ client.calls = 0 \/ (position = "confirmed" /\ wait = 0)
    /\ LET after == CASE position = "confirmed" -> client.confirmed
                      [] position = "history" -> 0
                      [] OTHER -> Latest + 1
           proof == EventAllowed(id, actor)
       IN poll' = [phase |-> IF proof THEN IF wait = 0 \/ Ready(after) THEN "deliver" ELSE "initial"
                             ELSE "done",
                   id |-> id, actor |-> actor, target |-> Target(id), proof |-> proof,
                   after |-> after, initialSeq |-> Latest, registeredSeq |-> 0,
                   recheckSeq |-> 0, deadline |-> now + wait, wake |-> "initial",
                   response |-> IF proof THEN None ELSE Denied]
    /\ UNCHANGED <<db, grants, readable, now, client, scan>>

Register ==
    /\ poll.phase = "initial"
    /\ poll' = [poll EXCEPT !.phase = "registered", !.registeredSeq = Latest]
    /\ UNCHANGED <<db, grants, readable, now, client, scan>>

Recheck ==
    /\ poll.phase = "registered"
    /\ LET ready == Ready(poll.after) \/ now >= poll.deadline
       IN poll' = [poll EXCEPT !.recheckSeq = Latest,
            !.phase = IF ready /\ Fault # "skip-event-recheck" THEN "deliver" ELSE "waiting",
            !.wake = IF ready /\ Fault # "skip-event-recheck" THEN
                       IF Ready(poll.after) THEN "recheck" ELSE "timeout" ELSE "wait"]
    /\ UNCHANGED <<db, grants, readable, now, client, scan>>

Wake ==
    /\ poll.phase = "waiting"
    /\ ~CurrentRead(poll.id, poll.actor) \/ db.terminal \/ Latest > poll.recheckSeq \/ now >= poll.deadline
    /\ poll' = [poll EXCEPT !.phase = "deliver",
           !.wake = IF ~CurrentRead(poll.id, poll.actor) THEN "revoked"
                    ELSE IF db.terminal \/ Latest > poll.recheckSeq THEN "notification" ELSE "timeout"]
    /\ UNCHANGED <<db, grants, readable, now, client, scan>>

Deliver ==
    /\ poll.phase = "deliver"
    /\ LET reply == Window(poll.after)
           allowed == EventAllowed(poll.id, poll.actor) \/ (Fault = "stale-event-proof" /\ poll.proof)
       IN poll' = [poll EXCEPT !.phase = "done", !.response =
          IF ~allowed THEN Denied
          ELSE IF Fault = "advance-empty-event" /\ poll.wake = "timeout" /\ reply.items = <<>>
               THEN [reply EXCEPT !.nextAfterSeq = @ + 1] ELSE reply]
    /\ UNCHANGED <<db, grants, readable, now, client, scan>>

AcceptPage ==
    /\ poll.phase = "done" /\ poll.response # Denied
    /\ LET reply == poll.response
       IN IF reply.resetRequired THEN
             client' = [client EXCEPT !.snapshot = None, !.calls = @ + 1, !.reset = TRUE]
          ELSE /\ reply.nextAfterSeq >= client.confirmed
               /\ client' = [client EXCEPT !.confirmed = reply.nextAfterSeq,
                   !.latestSeen = reply.latestSeq, !.calls = @ + 1]
    /\ poll' = [phase |-> "idle"]
    /\ UNCHANGED <<db, grants, readable, now, scan>>

CommitEvent(terminal) ==
    /\ ~db.terminal /\ Latest < 4
    /\ poll.phase # "idle" \/ client.snapshot # None
    /\ db' = [db EXCEPT !.log = Append(@, Event(Latest + 1, terminal)), !.terminal = terminal]
    /\ UNCHANGED <<grants, readable, now, client, poll, scan>>
Tick ==
    /\ now = 0 /\ poll.phase \in {"initial", "registered", "waiting"}
    /\ now' = 1 /\ UNCHANGED <<db, grants, readable, client, poll, scan>>

\* On the wire highWater and afterNo are numeric fields, not credentials. The
\* client retains the origin (including scope and filter) and only continues
\* that scan. Each server call independently resolves the job and authorizes
\* using the current trusted principal and delegation context. An authorized
\* call with different bounds/filter is a different scan, not distinguishable
\* from continuation by the numeric wire fields alone.
Bind(id, actor, scope, unresolved) == [id |-> id, target |-> Target(id), actor |-> actor,
                                      scope |-> scope, unresolved |-> unresolved]
TrustedScope(binding) == binding.scope = "direct"
RefReadable(binding, row) ==
    /\ binding.target # "deployment" \/ Fault = "private-failure-ref"
    /\ (IF Fault = "partial-failure-closure" THEN {row.item, "attachment", "source"}
        ELSE Closure(row.item)) \subseteq readable
GetMigrationFailures(binding, after, high, limit) ==
    IF ~CurrentRead(binding.id, binding.actor) \/ ~TrustedScope(binding) THEN Denied ELSE
    O!FailureWindow(FailureRows(binding.id), after, limit, high, binding.unresolved,
                    LAMBDA row : RefReadable(binding, row))

FirstFailurePage(actor) ==
    /\ scan.phase = "idle"
    /\ LET b == Bind(DbJob, actor, "direct", TRUE)
           reply == GetMigrationFailures(b, 0, Len(db.failures), 1)
       IN scan' = [phase |-> IF reply = Denied THEN "denied-first" ELSE "first",
                   origin |-> b, request |-> b, first |-> reply, response |-> reply]
    /\ UNCHANGED <<db, grants, readable, now, client, poll>>

ContinueFailures(change) ==
    /\ scan.phase = "first" /\ scan.first.hasMore
    /\ LET b == CASE change = "target" -> Bind("memory-job", "config-admin", "direct", TRUE)
                   [] change = "scope" -> [scan.origin EXCEPT !.scope = "other-delegation"]
                   [] change = "filter" -> [scan.origin EXCEPT !.unresolved = FALSE]
                   [] OTHER -> scan.origin
           attempt == b = scan.origin \/ Fault = "unbound-failure-scan"
           high == IF Fault = "moving-failure-high-water" THEN Len(db.failures) ELSE scan.first.highWater
       IN scan' = [scan EXCEPT !.phase = IF attempt THEN "continued" ELSE "client-rejected",
              !.request = b, !.response = IF attempt
                  THEN GetMigrationFailures(b, scan.first.nextAfterNo, high, 2) ELSE InvalidContinuation]
    /\ UNCHANGED <<db, grants, readable, now, client, poll>>

AppendFailure ==
    /\ scan.phase = "first" /\ Len(db.failures) = 3
    /\ db' = [db EXCEPT !.failures = Append(@, Failure(ItemRef(DbJob, 4)))]
    /\ UNCHANGED <<grants, readable, now, client, poll, scan>>
ResolveFailure ==
    /\ scan.phase = "first" /\ db.failures[2].state = "open"
    /\ db' = [db EXCEPT !.failures[2].state = "resolved"]
    /\ UNCHANGED <<grants, readable, now, client, poll, scan>>
RevokeSource ==
    /\ scan.phase = "first" /\ "transitive-source" \in readable
    /\ readable' = readable \ {"transitive-source"}
    /\ UNCHANGED <<db, grants, now, client, poll, scan>>
RevokeManager ==
    /\ IF FailureScenario THEN scan.phase = "first"
       ELSE poll.phase \in {"initial", "registered", "waiting", "deliver"}
    /\ Grant(DbJob, Role(DbJob)) \in grants
    /\ grants' = grants \ {Grant(DbJob, Role(DbJob))}
    /\ UNCHANGED <<db, readable, now, client, poll, scan>>

Next == RevokeManager \/ IF FailureScenario THEN
    \/ (\E actor \in {Role(DbJob), OtherRole(DbJob)} : FirstFailurePage(actor))
    \/ (\E change \in {"none", "target", "scope", "filter"} : ContinueFailures(change))
    \/ AppendFailure \/ ResolveFailure \/ RevokeSource
ELSE
    \/ GetSnapshot(DbJob, Role(DbJob))
    \/ (\E actor \in {Role(DbJob), OtherRole(DbJob)}, position \in {"confirmed", "history", "future"},
           wait \in 0..1 : StartPoll(DbJob, actor, position, wait))
    \/ Register \/ Recheck \/ Wake \/ Tick \/ Deliver \/ AcceptPage
    \/ (\E terminal \in BOOLEAN : CommitEvent(terminal))
Spec == Init /\ [][Next]_vars

EventDeliveryUsesCurrentTarget == [][(poll' # poll /\ poll'.phase = "done") =>
    /\ poll'.response # None
    /\ (poll'.response = Denied \/ CurrentRead(poll'.id, poll'.actor))]_vars
RegisterRechecksLog == [][(poll.phase = "registered" /\ poll'.phase = "waiting") =>
    (~Ready(poll.after) /\ now < poll.deadline /\ poll.registeredSeq <= Latest)]_vars
EventPositions == [][(poll.phase = "deliver" /\ poll'.phase = "done" /\ poll'.response # Denied) =>
    LET r == poll'.response
    IN /\ r.latestSeq = Latest /\ r.terminal = db.terminal /\ Len(r.items) <= Limit
       /\ r.resetRequired = (poll.after < Floor \/ poll.after > Latest)
       /\ IF r.resetRequired THEN r.items = <<>> /\ r.nextAfterSeq = poll.after
          ELSE /\ r.nextAfterSeq = poll.after + Len(r.items) /\ r.nextAfterSeq <= r.latestSeq
               /\ r.items = SubSeq(db.log, poll.after + 1, r.nextAfterSeq)
               /\ (poll.after < r.latestSeq => Len(r.items) > 0)]_vars
MonotonicProgress == [][(/\ Len(db'.log) >= Latest /\ SubSeq(db'.log, 1, Latest) = db.log
    /\ client'.confirmed >= client.confirmed /\ client'.latestSeen >= client.latestSeen
    /\ \A i \in 1..Len(db'.log) : db'.log[i].seq = i
                               /\ (i > 1 => db'.log[i - 1].version <= db'.log[i].version))]_vars

FailureContinuationBound == scan.phase = "continued" => scan.request = scan.origin
FailureDelivery == [][(scan' # scan /\ scan'.phase \in {"first", "denied-first", "continued"}) =>
    LET res == scan'.response
        b == scan'.request
        first == scan'.phase # "continued"
        after == IF first THEN 0 ELSE scan.first.nextAfterNo
        rows == FailureRows(b.id)
        end == IF first THEN Len(rows) ELSE scan.first.highWater
        limit == IF first THEN 1 ELSE 2
        eligible == SelectSeq([i \in 1..Len(rows) |-> i], LAMBDA i : after < i /\ i <= end
                       /\ (~b.unresolved \/ rows[i].state \in {"open", "inflight"}))
    IN IF ~CurrentRead(b.id, b.actor) \/ ~TrustedScope(b) THEN res = Denied ELSE
       /\ res # Denied /\ res.highWater = end
       /\ Len(res.items) = O!Min(limit, Len(eligible)) /\ res.hasMore = (Len(eligible) > limit)
       /\ res.nextAfterNo = (IF Len(res.items) = 0 THEN after ELSE eligible[Len(res.items)])
       /\ \A i \in 1..Len(res.items) :
          LET item == res.items[i]
              row == rows[eligible[i]]
              expose == Target(b.id) # "deployment" /\ Closure(row.item) \subseteq readable
          IN /\ item.failureNo = eligible[i] /\ item.status = row.state /\ item.mode = row.mode
             /\ DOMAIN item = {"failureNo", "status", "mode"} \cup (IF expose THEN {"itemRef"} ELSE {})
             /\ expose => item.itemRef = row.item]_vars

PollReply == poll.phase = "done" /\ poll.response # Denied
NoRegistrationGapDelivery == [](~(PollReply /\ poll.wake = "recheck"
    /\ poll.initialSeq < poll.registeredSeq /\ poll.response.items # <<>>))
NoNotifiedDelivery == [](~(PollReply /\ poll.wake = "notification" /\ poll.response.items # <<>>))
NoTimeout == [](~(PollReply /\ poll.wake = "timeout" /\ poll.response.items = <<>>
    /\ ~poll.response.resetRequired /\ poll.response.nextAfterSeq = poll.after))
NoRevokedPoll == [](~(poll.phase = "done" /\ poll.wake = "revoked" /\ poll.response = Denied))
NoRevokedDelivery == [](~(poll.phase = "done" /\ poll.wake = "notification"
    /\ poll.response = Denied /\ poll.proof))
NoOldReset == [](~(PollReply /\ poll.response.resetRequired /\ poll.after < Floor))
NoFutureReset == [](~(PollReply /\ poll.response.resetRequired /\ poll.after > Latest))
NoEventRebootstrap == [](~(poll.phase = "idle" /\ client.calls = 1 /\ client.reset /\ client.snapshot # None
    /\ client.snapshot # Denied /\ client.snapshot.lastEventSeq = client.confirmed
    /\ client.confirmed = client.latestSeen /\ client.confirmed > 1))
NoTerminalDrain == [](~(PollReply /\ poll.response.terminal /\ poll.response.items # <<>>
    /\ poll.response.nextAfterSeq = poll.response.latestSeq))
NoAcknowledgedContinuation == [](~(PollReply /\ client.calls = 1 /\ client.confirmed > 1
    /\ poll.after = client.confirmed /\ Len(poll.response.items) = 1))
NoWrongRoleDenied == [](~(poll.phase = "done" /\ poll.actor = OtherRole(DbJob) /\ poll.response = Denied))
NoWrongDeploymentRoleDenied == [](~(poll.phase = "done" /\ poll.target = "deployment"
    /\ poll.actor = "kb-admin" /\ poll.response = Denied))
NoDeploymentEvents == [](~(PollReply /\ poll.target = "deployment" /\ poll.response.items # <<>>))

NoFrozenFailurePage == [](~(scan.phase = "continued" /\ scan.response # Denied
    /\ Len(db.failures) = 4 /\ db.failures[2].state = "resolved" /\ "transitive-source" \notin readable
    /\ scan.response.highWater = 3 /\ scan.response.nextAfterNo = 3 /\ ~scan.response.hasMore
    /\ Len(scan.response.items) = 1 /\ scan.response.items[1].failureNo = 3
    /\ "itemRef" \notin DOMAIN scan.response.items[1]))
NoRevokedFailurePage == [](~(scan.phase = "continued" /\ scan.response = Denied))
NoMismatchedFailureScope == [](~(scan.phase = "client-rejected" /\ scan.request.scope # scan.origin.scope))
NoMismatchedFailureTarget == [](~(scan.phase = "client-rejected" /\ scan.request.target # scan.origin.target))
NoMismatchedFailureFilter == [](~(scan.phase = "client-rejected" /\ scan.request.unresolved # scan.origin.unresolved))
NoPrivateFailurePage == [](~(scan.phase = "first" /\ scan.origin.target = "deployment"
    /\ Len(scan.response.items) = 1 /\ "itemRef" \notin DOMAIN scan.response.items[1]))
NoPrivateFailureContinuation == [](~(scan.phase = "continued" /\ scan.origin.target = "deployment"
    /\ scan.response # Denied /\ "transitive-source" \in readable /\ Len(scan.response.items) = 2
    /\ \A i \in 1..2 : "itemRef" \notin DOMAIN scan.response.items[i]))
NoVisibleFailureRef == [](~(scan.phase = "first" /\ scan.origin.target = "kb"
    /\ Len(scan.response.items) = 1 /\ "itemRef" \in DOMAIN scan.response.items[1]
    /\ scan.response.items[1].itemRef = "doc-a"))
=============================================================================
