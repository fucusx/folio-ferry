--------------------------- MODULE Authorization ---------------------------
EXTENDS Naturals

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"local", "group", "checks"}

(* Two libraries, one document per library, one shared group, one serialized
   durable host plan per execution, two worker generations, one in-flight
   request and one delivery. No fairness or progress is promised. Only the
   trusted writer changes modeled grants; marker anomalies are observations
   during recovery, not a second writer. A local plan unlinks A from the
   shared group; the cross-scope plan also revokes the common membership in
   its second batch and uses the global barrier. Read tokens are opaque. A
   successful fully consistent check sees the current host relationships;
   additional batches must use its exact snapshot. Locking, transactional
   storage and trusted context construction are abstracted as atomic actions. *)
Scopes == {"A", "B"}
Global == "global"
GateIds == Scopes \cup {Global}
Relevant(scopes) == scopes \cup {Global}
Affected == IF Scenario = "group" THEN {Global} ELSE {"A"}
PlanLength == IF Scenario = "group" THEN 2 ELSE 1
ChangeId == IF Scenario = "group" THEN "group-revoke" ELSE "local-revoke"
CommandRef == "retained-command"
No == "none"
Absent == [present |-> FALSE]
InitialMarker == IF Scenario = "group" THEN {} ELSE {"current-before-change"}
MarkerAfter(i) == CASE i = 0 -> InitialMarker
                    [] i = 1 -> {"batch-A"}
                    [] OTHER -> {"batch-B"}
ExpectedRelations(i) ==
    [links |-> IF i = 0 THEN Scopes ELSE {"B"}, member |-> i < 2]

VARIABLES gates, host, intent, world, pending, delivery
vars == <<gates, host, intent, world, pending, delivery>>

Init ==
    /\ gates = [g \in GateIds |-> [opened |-> TRUE, epoch |-> 0,
                                  change |-> No, receipt |-> InitialMarker]]
    /\ host = [marker |-> InitialMarker, relations |-> [links |-> Scopes, member |-> TRUE]]
    /\ intent = [stage |-> "idle", id |-> No, ref |-> No, confirmed |-> 0,
                 seals |-> [g \in GateIds |-> 0], worker |-> 0,
                 outcome |-> "ready", evidence |-> Absent, completion |-> Absent]
    /\ world = "initial"
    /\ pending = Absent
    /\ delivery = Absent

Open(scopes) == \A g \in Relevant(scopes) : gates[g].opened

StartChange ==
    /\ Scenario \in {"local", "group"}
    /\ intent.stage = "idle"
    /\ gates' = [g \in GateIds |-> IF g \in Affected
                 THEN [gates[g] EXCEPT !.opened = FALSE, !.epoch = @ + 1,
                                       !.change = ChangeId]
                 ELSE gates[g]]
    /\ intent' = [intent EXCEPT !.stage = "writing", !.id = ChangeId,
                 !.ref = CommandRef, !.worker = 1,
                 !.seals = [g \in GateIds |-> gates'[g].epoch]]
    /\ UNCHANGED <<host, world, pending, delivery>>

ExactSeal == \A g \in Affected :
    /\ ~gates[g].opened
    /\ gates[g].change = intent.id
    /\ gates[g].epoch = intent.seals[g]

ReplaceBatch(i) == [marker |-> MarkerAfter(i),
                    relations |-> IF i = 1 THEN [host.relations EXCEPT !.links = @ \ {"A"}]
                                  ELSE [host.relations EXCEPT !.member = FALSE]]

(* Set equality implements MUST_MATCH for a singleton current relation, or
   MUST_NOT_MATCH for initial absence. The marker and the relation delta
   commit together. A retry of an older batch cannot pass after replacement. *)
WriteBatch(i, reply) ==
    /\ intent.stage = "writing" /\ intent.ref = CommandRef
    /\ ExactSeal
    /\ \/ /\ i = intent.confirmed + 1
          /\ intent.outcome \in {"ready", "retry"}
       \/ /\ i <= intent.confirmed
          /\ reply = "ack"
    /\ (host.marker = MarkerAfter(i - 1) \/ Fault = "unconditional-batch")
    /\ host' = IF reply = "lost-before" THEN host ELSE ReplaceBatch(i)
    /\ intent' = IF i <= intent.confirmed THEN intent
                 ELSE IF reply = "ack"
                    THEN [intent EXCEPT !.confirmed = i, !.outcome = "ready"]
                    ELSE [intent EXCEPT !.outcome = "unknown"]
    /\ UNCHANGED <<gates, world, pending, delivery>>

(* An authoritative read may return old, new, ambiguous or an unverifiable
   relation result. The ambiguous cases model a lost consistency guarantee;
   a partial relation result is not confirmation even with the right marker. *)
ReadMarker(kind, i) == CASE kind = "foreign" -> {"foreign"}
                          [] kind = "multiple" -> MarkerAfter(i) \cup {"foreign"}
                          [] OTHER -> host.marker
ReadRelations(kind) == IF kind = "partial" THEN Absent ELSE host.relations

Reconcile(kind) ==
    /\ intent.stage = "writing" /\ intent.outcome = "unknown"
    /\ intent.ref = CommandRef /\ ExactSeal
    /\ LET i == intent.confirmed + 1
           marker == ReadMarker(kind, i)
           relations == ReadRelations(kind)
           readout == [marker |-> marker, relations |-> relations, batch |-> i]
       IN intent' =
          IF marker = MarkerAfter(i - 1)
          THEN [intent EXCEPT !.outcome = "retry"]
          ELSE IF /\ marker = MarkerAfter(i)
                  /\ (relations = ExpectedRelations(i) \/ Fault = "marker-only")
          THEN [intent EXCEPT !.confirmed = i, !.outcome = "ready", !.evidence = readout]
          ELSE [intent EXCEPT !.outcome = IF kind = "partial" THEN "unknown" ELSE "blocked"]
    /\ UNCHANGED <<gates, host, world, pending, delivery>>

TakeOver ==
    /\ intent.stage = "writing" /\ intent.worker = 1
    /\ intent' = [intent EXCEPT !.worker = 2]
    /\ UNCHANGED <<gates, host, world, pending, delivery>>

(* First claim survives as a stale reopen attempt after TakeOver. Also
   exercise matching worker claims with a stale epoch or change ID. *)
Ticket(worker) == [id |-> ChangeId, epochs |-> intent.seals, worker |-> worker]
ReopenTickets == {Ticket(w) : w \in 1..intent.worker}
    \cup {[Ticket(intent.worker) EXCEPT !.id = No],
          [Ticket(intent.worker) EXCEPT !.epochs = [g \in GateIds |-> 0]]}

Reopen(ticket) ==
    /\ intent.stage = "writing" /\ intent.ref = CommandRef
    /\ intent.confirmed = PlanLength /\ intent.outcome = "ready"
    /\ host.marker = MarkerAfter(PlanLength)
    /\ ExactSeal
    /\ ((ticket.id = intent.id /\ ticket.epochs = intent.seals) \/ Fault = "stale-seal")
    /\ (ticket.worker = intent.worker \/ (Fault = "stale-writer" /\ ticket.worker = 1))
    /\ gates' = [g \in GateIds |-> IF g \in Affected
                  THEN [gates[g] EXCEPT !.opened = TRUE, !.receipt = host.marker]
                  ELSE gates[g]]
    /\ intent' = [intent EXCEPT !.stage = "done", !.completion = ticket]
    /\ UNCHANGED <<host, world, pending, delivery>>

(* Fixtures keep document grants separate from parent listing. A human
   with A's direct grant has no right to list A or see its parent metadata.
   The group confers parent read in both scopes; explicit deny takes priority. *)
ParentRead(subject, s) ==
    subject = "group-human" /\ host.relations.member /\ s \in host.relations.links

DocumentRead(subject, s) ==
    /\ ~(subject = "blocked-agent" /\ s = "A")
    /\ \/ ParentRead(subject, s)
       \/ subject \in {"agent", "blocked-agent"}
       \/ subject = "direct-human" /\ s = "A"

PublishRight(subject) == subject \in {"group-human", "agent"}
PurposeApproved(c) ==
    c.actor = "agent" /\ c.human = "group-human" /\ world \notin {"approval", "runtime", "model"}

Context(name) ==
    LET delegated == name \notin {"direct", "group"}
        human == CASE name = "direct" -> "direct-human"
                    [] name = "guest" -> "guest-human"
                    [] OTHER -> "group-human"
    IN [human |-> human,
        actor |-> IF ~delegated THEN human
                  ELSE IF name = "blocked" THEN "blocked-agent" ELSE "agent",
        delegate |-> IF delegated THEN name ELSE No,
        generation |-> IF delegated /\ world = "delegation" THEN 2 ELSE 1,
        scope |-> IF name = "narrow" THEN {"A"} ELSE Scopes,
        actions |-> IF name = "narrow" THEN {"read"} ELSE {"read", "publish", "dispatch"},
        uses |-> IF name = "narrow" THEN {"response"} ELSE {"response", "commit", "model"},
        expires |-> IF delegated THEN 1 ELSE 3]

Req(scope, ctx, use, view, omitted) ==
    [scope |-> scope, ctx |-> ctx, use |-> use, view |-> view, omitted |-> omitted,
     digest |-> "original"]
Direct == Req({"A"}, "direct", "response", "document", FALSE)
GroupA == Req({"A"}, "group", "response", "document", FALSE)
GroupB == Req({"B"}, "group", "response", "document", FALSE)
ListA == Req({"A"}, "direct", "response", "parent-list", FALSE)
Mixed == Req(Scopes, "full", "response", "derived", FALSE)
Commit == Req({"A"}, "full", "commit", "document", FALSE)
Send == Req({"A"}, "full", "model", "document", FALSE)
NarrowRead == [Direct EXCEPT !.ctx = "narrow"]
Requests == CASE Scenario = "local" -> {Direct, GroupA, GroupB}
              [] Scenario = "group" -> {Direct, GroupA, GroupB, Mixed}
              [] OTHER -> {Direct, ListA, Mixed, Commit, Send,
                            [Mixed EXCEPT !.omitted = TRUE],
                            [Mixed EXCEPT !.ctx = "blocked"],
                            [Mixed EXCEPT !.ctx = "guest"],
                            [Mixed EXCEPT !.ctx = "narrow"],
                            [Send EXCEPT !.ctx = "narrow"], NarrowRead}

RequiredSources(r) == r.scope
ClaimedSources(r) == IF r.omitted THEN r.scope \ {"B"} ELSE r.scope
ActionOf(r) == CASE r.use = "model" -> "dispatch"
                  [] r.use = "commit" -> "publish"
                  [] OTHER -> "read"
SourceOpen(r) == Open(RequiredSources(r))
Now == CASE world = "time" -> 1 [] world = "deadline" -> 2 [] OTHER -> 0
Deadline == 2
Published(s) == ~(world = "withdrawn" /\ s = "A")
DependencyHead(s) == IF world = "revision" /\ s = "A" THEN 2 ELSE 1

Allowed(r) ==
    LET c == Context(r.ctx)
        subjects == {c.human, c.actor}
    IN /\ ClaimedSources(r) = RequiredSources(r)
       /\ RequiredSources(r) \subseteq c.scope
       /\ ActionOf(r) \in c.actions /\ r.use \in c.uses
       /\ Now < c.expires /\ Now < Deadline
       /\ \A s \in RequiredSources(r) :
           /\ Published(s)
           /\ \A who \in subjects :
                 IF r.view = "parent-list" THEN ParentRead(who, s)
                 ELSE DocumentRead(who, s)
       /\ (r.use = "commit" => (\A who \in subjects : PublishRight(who)))
       /\ (r.use = "model" => PurposeApproved(c))

ReadStamp(r) ==
    [epochs |-> [g \in Relevant(ClaimedSources(r)) |-> gates[g].epoch],
     heads |-> [s \in ClaimedSources(r) |-> <<DependencyHead(s), Published(s)>>],
     config |-> IF world = "config" THEN 2 ELSE 1,
     pointer |-> IF world = "pointer" THEN 2 ELSE 1,
     limits |-> IF world = "runtime" THEN 2 ELSE 1,
     model |-> IF world = "model" THEN 2 ELSE 1,
     purposePolicy |-> IF world = "approval" THEN 2 ELSE 1]
Bind(r) == [request |-> r, context |-> Context(r.ctx), deadline |-> Deadline]

Capture(r) ==
    /\ delivery = Absent /\ pending = Absent /\ Open(ClaimedSources(r))
    /\ pending' = [phase |-> "captured", bound |-> Bind(r), stamp |-> ReadStamp(r),
                   primary |-> No, batches |-> No, result |-> No]
    /\ UNCHANGED <<gates, host, intent, world, delivery>>

(* Fault injection varies only the adapter check, not the authoritative
   closure used by the final assertion. Under the baseline a discovered
   missing source invalidates the entire attempt. *)
Check(kind) ==
    /\ pending # Absent /\ pending.phase = "captured"
    /\ LET r == pending.bound.request
       IN /\ Open(ClaimedSources(r))
          /\ pending' = [pending EXCEPT !.phase = "checked", !.primary = host.marker,
               !.batches = [s \in ClaimedSources(r) |->
                   IF kind = "different-snapshot" /\ s = "B" THEN {"other-snapshot"}
                   ELSE host.marker],
               !.result = CASE kind = "unknown" -> "unknown"
                            [] kind = "partial" -> "partial"
                            [] Allowed(r) -> "allow"
                            [] Fault = "incomplete-closure" /\ r.omitted /\
                               Allowed([r EXCEPT !.scope = ClaimedSources(r), !.omitted = FALSE]) -> "allow"
                            [] OTHER -> "deny"]
    /\ UNCHANGED <<gates, host, intent, world, delivery>>

ProofAllows(p) ==
    /\ p.result = "allow"
    /\ \A s \in ClaimedSources(p.bound.request) : p.batches[s] = p.primary

(* "delegation" refreshes the trusted context binding rather than directly
   mutating host relations; strict authorization changes use StartChange. *)
AdvanceWorld(to) ==
    /\ Scenario = "checks" /\ world = "initial"
    /\ world' = to
    /\ UNCHANGED <<gates, host, intent, pending, delivery>>

(* Parent metadata is a separate current permission, never implied by a
   document grant. A deliverable effect includes the audited binding. *)
ParentMetadata(r) == {s \in r.scope :
    LET c == Context(r.ctx)
    IN ParentRead(c.human, s) /\ ParentRead(c.actor, s)}

Deliver(r) ==
    /\ delivery = Absent /\ pending # Absent /\ pending.phase = "checked"
    /\ \/ ProofAllows(pending)
       \/ (Fault = "unknown-proof" /\ pending.result \in {"unknown", "partial"})
       \/ (Fault = "mixed-snapshot" /\ pending.result = "allow")
    /\ SourceOpen(r)
    /\ \/ pending.bound = Bind(r)
       \/ /\ Fault = "wrong-context" /\ r.ctx # pending.bound.request.ctx
       \/ /\ Fault = "wrong-payload" /\ r.digest # pending.bound.request.digest
    /\ Now < Context(r.ctx).expires /\ Now < pending.bound.deadline
    /\ LET current == ReadStamp(r)
       IN \/ pending.stamp = current
          \/ /\ Fault = "stale-epoch" /\ [pending.stamp EXCEPT !.epochs = current.epochs] = current
          \/ /\ Fault = "stale-head" /\ [pending.stamp EXCEPT !.heads = current.heads] = current
    /\ delivery' = [request |-> r, outcome |-> "allowed", parentMetadata |-> ParentMetadata(r)]
    /\ UNCHANGED <<gates, host, intent, world, pending>>

Refuse ==
    /\ delivery = Absent /\ pending # Absent /\ pending.phase = "checked"
    /\ LET r == pending.bound.request
       IN /\ \/ ~ProofAllows(pending)
             \/ ~SourceOpen(r)
             \/ pending.bound # Bind(r)
             \/ Now >= Context(r.ctx).expires \/ Now >= pending.bound.deadline
             \/ pending.stamp # ReadStamp(r)
          /\ delivery' = [request |-> r, outcome |-> "refused", parentMetadata |-> {}]
    /\ UNCHANGED <<gates, host, intent, world, pending>>

TryDelivery == IF pending = Absent THEN FALSE
    ELSE LET r == pending.bound.request
         IN \/ Deliver(r)
            \/ Scenario = "checks" /\ r.ctx = "full" /\ Deliver([r EXCEPT !.ctx = "guest"])
            \/ Scenario = "checks" /\ Deliver([r EXCEPT !.digest = "other"])

Next ==
    \/ StartChange
    \/ \E i \in 1..PlanLength, reply \in {"ack", "lost-before", "lost-after"} : WriteBatch(i, reply)
    \/ \E kind \in {"exact", "partial", "foreign", "multiple"} : Reconcile(kind)
    \/ TakeOver
    \/ \E ticket \in ReopenTickets : Reopen(ticket)
    \/ \E r \in Requests : Capture(r)
    \/ \E kind \in (IF Scenario = "checks" THEN {"exact", "partial", "unknown", "different-snapshot"}
                    ELSE {"exact"}) : Check(kind)
    \/ \E to \in {"time", "deadline", "revision", "config", "runtime", "model", "pointer",
                 "withdrawn", "delegation", "approval"} : AdvanceWorld(to)
    \/ TryDelivery
    \/ Refuse

Spec == Init /\ [][Next]_vars

ClosedUntilConfirmed ==
    /\ intent.stage = "writing" => ExactSeal
    /\ intent.stage = "done" =>
         /\ host.relations = ExpectedRelations(PlanLength)
         /\ host.marker = MarkerAfter(PlanLength)
         /\ \A g \in Affected :
             /\ gates[g].opened /\ gates[g].epoch = intent.seals[g]
             /\ gates[g].change = ChangeId /\ gates[g].receipt = host.marker
    /\ \A g \in GateIds \ Affected : gates[g].opened /\ gates[g].epoch = 0

AtomicConditionalBatch == [] [host' # host =>
    /\ intent.stage = "writing" /\ ExactSeal
    /\ \E i \in 1..PlanLength :
        /\ i = intent.confirmed + 1
        /\ host.marker = MarkerAfter(i - 1)
        /\ host'.marker = MarkerAfter(i)
        /\ host'.relations = ExpectedRelations(i)]_vars

VerifiedReconciliation == intent.evidence # Absent =>
    LET e == intent.evidence
    IN /\ e.marker = MarkerAfter(e.batch)
       /\ e.relations = ExpectedRelations(e.batch)
       /\ e.batch <= intent.confirmed

FreshReopen == [] [intent.stage = "writing" /\ intent.stage' = "done" =>
    /\ ExactSeal /\ intent.id = ChangeId /\ intent.ref = CommandRef
    /\ intent'.completion = [id |-> intent.id, epochs |-> intent.seals, worker |-> intent.worker]
    /\ intent.confirmed = PlanLength /\ host.relations = ExpectedRelations(PlanLength)]_vars

AuthorizedDelivery == [] [delivery = Absent /\ delivery' # Absent /\ delivery'.outcome = "allowed" =>
    LET r == delivery'.request IN
    /\ SourceOpen(r) /\ Allowed(r)
    /\ pending # Absent /\ pending.phase = "checked" /\ ProofAllows(pending)
    /\ pending.bound = Bind(r) /\ pending.stamp = ReadStamp(r)
    /\ delivery'.parentMetadata \subseteq ParentMetadata(r)]_vars

NoDirectRead == [] ~(delivery # Absent /\ delivery.outcome = "allowed" /\
    delivery.request = Direct /\ delivery.parentMetadata = {})

NoIndependentRead == [] [~(delivery = Absent /\ intent.stage = "writing" /\
    intent.outcome = "blocked" /\ ~gates["A"].opened /\ delivery' # Absent /\
    delivery'.request = GroupB /\ delivery'.outcome = "allowed")]_vars

NoRetryOldMarker == [] ~(intent.outcome = "retry" /\ host.marker = MarkerAfter(intent.confirmed))

NoRecoveredGroupRead == [] ~(intent.stage = "done" /\ intent.evidence # Absent /\
    ~host.relations.member /\ delivery # Absent /\ delivery.outcome = "allowed" /\
    delivery.request = Direct /\ pending.stamp.epochs[Global] = gates[Global].epoch)

NoStaleRefusalAfterReopen == [] [~(delivery = Absent /\ intent.stage = "done" /\
    delivery' # Absent /\ delivery'.request = GroupB /\ delivery'.outcome = "refused" /\
    ProofAllows(pending) /\ pending.stamp.epochs[Global] < gates[Global].epoch)]_vars

NoRevokedReadRefusal == [] ~(intent.stage = "done" /\ delivery # Absent /\
    delivery.request = GroupA /\ delivery.outcome = "refused" /\
    pending.result = "deny" /\ pending.stamp.epochs[Global] = gates[Global].epoch)

NoModelDispatch == [] ~(delivery # Absent /\ delivery.outcome = "allowed" /\ delivery.request = Send)
NoArtifactCommit == [] ~(delivery # Absent /\ delivery.outcome = "allowed" /\ delivery.request = Commit)
NoMixedSourceRead == [] ~(delivery # Absent /\ delivery.outcome = "allowed" /\ delivery.request = Mixed)
NoParentListRefusal == [] ~(delivery # Absent /\ delivery.outcome = "refused" /\ delivery.request = ListA /\ pending.result = "deny")
NoNarrowRead == [] ~(delivery # Absent /\ delivery.outcome = "allowed" /\ delivery.request = NarrowRead)
NoExpiredDelegateRefusal == [] [~(world = "time" /\ delivery = Absent /\
    delivery' # Absent /\ delivery'.request = NarrowRead /\ delivery'.outcome = "refused" /\
    ProofAllows(pending))]_vars
=============================================================================
