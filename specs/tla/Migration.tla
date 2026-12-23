------------------------------- MODULE Migration -------------------------------
EXTENDS Integers, FiniteSets, Sequences

Observation == INSTANCE MigrationReadProjection

CONSTANTS Scenario, Fault
VARIABLES head, history, delta, preview, plan, shadow, work, job,
          checks, failures, ticket, repairs, events, audit, env, serving
vars == <<head, history, delta, preview, plan, shadow, work, job,
          checks, failures, ticket, repairs, events, audit, env, serving>>

\* One KB, original release 1, one tracked job (target 2), and an optional
\* replacement (3, not executed here). KB publication and manual editing share
\* a writer lock with cutover. Separately stored history is the authority used to
\* check the worker's replay of delta; it is not available to skip a missing row.
Docs == {"a", "b"}
Items == Docs \cup {"aIndex"}
Manager(actor) == actor \in {"operator", "manager", "delegate"}
Controller(actor, kind) == IF kind = "REBUILD_INDEX" THEN actor = "operator" ELSE Manager(actor)
Stages == {"PLANNED", "BACKFILL", "CATCH_UP", "VERIFYING"}
TerminalStates == {"SUCCEEDED", "FAILED", "CANCELLED"}
DoneStates == {"done", "reused", "obsolete"}
Modes == {"RETRY_ITEM", "RECOMPUTE", "RECONCILE"}
None == "none"
NoRow == [method |-> "absent"]
NoValue == [finite |-> FALSE]
NoView == [logical |-> "absent"]
NoReceipt == [seq |-> -1]
NoResponse == [denied |-> TRUE]
Min(a, b) == IF a < b THEN a ELSE b
Max(a, b) == IF a > b THEN a ELSE b
Positions(s) == 1..Len(s)

\* A fixed profile represents all model/preprocessor/tokenizer/shape facts for
\* an encoder. Derived values are symbolic but checked against frozen inputs.
\* Same dimensions alone would not establish reuse eligibility.
OldConfig == [profile |-> 1, hnsw |-> 16, query |-> 10, explicit |-> FALSE]
RequestedConfig == CASE Scenario = "Online" -> [OldConfig EXCEPT !.profile = 2]
                     [] Scenario = "Repair" -> [OldConfig EXCEPT !.hnsw = 32]
                     [] OTHER -> OldConfig
Route(old, candidate) ==
    CASE old = candidate -> "NOOP"
      [] old.profile # candidate.profile \/ old.hnsw # candidate.hnsw -> "ASYNC"
      [] old.query # candidate.query -> "HOT"
      [] OTHER -> "METADATA_ONLY"
Kind == IF Scenario \in {"Reindex", "BadReindex", "Recompute", "RebuildPreview"}
        THEN "REBUILD_INDEX" ELSE "CONFIG"
Mode == CASE Scenario \in {"Reindex", "BadReindex", "RebuildPreview"} -> "REINDEX"
          [] Scenario = "Recompute" -> "RECOMPUTE"
          [] OTHER -> "CONFIG"
CandidateConfig == IF Scenario = "Control" THEN [OldConfig EXCEPT !.hnsw = 32]
                   ELSE RequestedConfig
Layout(v) == [text |-> v, dense |-> v, views |-> v]
MixedLayout == [Layout(2) EXCEPT !.dense = Layout(1).dense]
EmptyLayout == Layout(0)
Source0 == [docs |-> [d \in Docs |-> 1], manual |-> 1]
WriterOps == <<"edit", "withdraw", "publish">>
Mutate(src, op) ==
    CASE op = "edit" -> [src EXCEPT !.manual = 2]
      [] op = "withdraw" -> [src EXCEPT !.docs["a"] = 0, !.manual = 0]
      [] op = "publish" -> [src EXCEPT !.docs["a"] = 2]
      [] OTHER -> src
CurrentSource == history[Len(history)].src
ContentSeq == Len(history)
ExpectedValue(d, rev, profile) == 100 * profile + 10 * rev + (IF d = "a" THEN 1 ELSE 2)
Row(d, rev, profile) == [doc |-> d, rev |-> rev, profile |-> profile,
                         value |-> ExpectedValue(d, rev, profile), finite |-> TRUE]
Cached(d, rev) == IF rev # 1 THEN NoValue
                 ELSE IF env.badCache /\ d = "a"
                      THEN [Row(d, rev, OldConfig.profile) EXCEPT !.finite = FALSE]
                      ELSE Row(d, rev, OldConfig.profile)
Compatible(d, rev) == rev > 0 /\ CurrentSource.docs[d] = rev /\ env.policy = 1
                     /\ Cached(d, rev) = Row(d, rev, plan.cfg.profile)
CanBuild(d, rev) == plan.mode # "REINDEX" \/ rev = 0 \/ Compatible(d, rev)
DocFor(d, src) == IF src.docs[d] = CurrentSource.docs[d] THEN src.docs[d] ELSE 0
Materialize(d, rev, force) ==
    IF rev = 0 THEN NoRow
    ELSE IF ~force /\ plan.mode # "RECOMPUTE" /\ Compatible(d, rev)
         THEN [row |-> Cached(d, rev), method |-> "copied"]
         ELSE [row |-> Row(d, rev, plan.cfg.profile), method |-> "encoded"]
Matches(data, d, rev, cfg) == IF rev = 0 THEN data = NoRow
                              ELSE IF data = NoRow THEN FALSE
                                   ELSE data.row = Row(d, rev, cfg.profile)
\* The retained manual view (logical id, edit version, evidence, physical id)
\* depends on both a@1 and b@1. Its physical endpoints are in the new namespace.
ManualView(src, physical) ==
    IF src.manual = 0 THEN NoView
    ELSE [logical |-> "manual-b", edit |-> src.manual, evidence |-> <<1, 1>>,
          endpoints |-> <<physical * 10 + 1, physical * 10 + 2>>]
StageView(src) ==
    IF src.manual = CurrentSource.manual /\ src.docs = CurrentSource.docs
    THEN ManualView(src, plan.layout.views) ELSE NoView

NoLease == [job |-> 0, shard |-> 0, policy |-> 0]
NoTicket == [deadline |-> 0]
NoPreview == [version |-> 0]
NoPlan == [version |-> 0, kind |-> None]
NoProof == [round |-> 0, seq |-> 0, lease |-> NoLease, results |-> [n \in {} |-> FALSE]]
NoActiveRepair == "absent"
JobId == "migration-2"
Intent == IF Kind = "REBUILD_INDEX" THEN [incident |-> "maintenance-incident", reason |-> "repair-layout"]
          ELSE None
SafeEvent(kind, version, phase) == [seq |-> Len(events) + 1, kind |-> kind,
                                       version |-> version, phase |-> phase]
VersionedEvent(kind, phase) == Append(events, SafeEvent(kind, job.version + 1, phase))
ProgressEvent(kind) == Append(events, SafeEvent(kind, job.version, job.phase))
Audit(kind, actor, version, expected) == [kind |-> kind, actor |-> actor,
                                          job |-> JobId, version |-> version, expected |-> expected,
                                          intent |-> Intent]
LatestCheck == IF Len(checks) = 0 THEN NoProof ELSE checks[Len(checks)]
Running == job.phase \in Stages /\ job.state = "RUNNING"
CurrentLease(l) == Running /\ l # NoLease /\ l = job.lease
                    /\ l.job = job.fence /\ l.shard = job.shardFence /\ l.policy = env.policy
Retire(j) == [j EXCEPT !.version = @ + 1, !.fence = @ + 1, !.shardFence = @ + 1,
                       !.lastLease = IF j.lease = NoLease THEN j.lastLease ELSE j.lease,
                       !.lease = NoLease, !.verified = 0]
EligiblePlan == IF plan.version = 0 THEN FALSE ELSE
    /\ head.active = plan.from /\ head.desired = plan.version /\ head.latest = plan.version
    /\ env.policy = plan.policy /\ env.ready /\ Controller(plan.actor, plan.kind)
CanExecute == CurrentLease(job.lease) /\ EligiblePlan
LiveJob == job.phase \notin TerminalStates \cup {"IDLE"}
ActiveRepairState == IF Len(repairs) = 0 THEN NoActiveRepair ELSE repairs[Len(repairs)].state
RepairInFlight == ActiveRepairState \in {"ACCEPTED", "RUNNING"}
Unresolved == {id \in Positions(failures) : failures[id].state \in {"open", "inflight"}}
OpenFailures == {id \in Unresolved : failures[id].state = "open"}
AllDone == \A item \in Items : work.status[item] \in DoneStates
RepairIds == IF Len(repairs) = 0 THEN {} ELSE repairs[Len(repairs)].ids
Receipt(planKey, seq) == [plan |-> planKey, seq |-> seq]

Init ==
    /\ head = [active |-> 1, desired |-> 1, latest |-> 1, build |-> None,
               layout |-> Layout(1), receipt |-> NoReceipt, activation |-> NoReceipt]
    /\ history = <<[src |-> Source0, route |-> 1]>> /\ delta = <<"base">>
    /\ preview = NoPreview /\ plan = NoPlan
    /\ shadow = [input |-> Source0, rows |-> [d \in Docs |-> NoRow], manual |-> NoView,
                  receipt |-> {}, layout |-> EmptyLayout]
    /\ work = [status |-> [i \in Items |-> "pending"], injected |-> FALSE]
    /\ job = [phase |-> "IDLE", state |-> "IDLE", version |-> 0, fence |-> 0,
               shardFence |-> 0, lease |-> NoLease, lastLease |-> NoLease,
               checkpoint |-> None, applied |-> 0, indexed |-> 0, verified |-> 0,
               terminalHead |-> 0]
    /\ checks = <<>> /\ failures = <<>> /\ ticket = NoTicket /\ repairs = <<>>
    /\ events = <<>> /\ audit = <<>>
    /\ env = [policy |-> 1, ready |-> TRUE, badCache |-> Scenario \in {"BadReindex", "Recompute"},
               paused |-> FALSE, expired |-> FALSE, now |-> 1, crash |-> "unused"]
    /\ serving = 1

PlanInput(actor) == [version |-> head.latest, from |-> head.active, kind |-> Kind,
                     mode |-> Mode, cfg |-> CandidateConfig, policy |-> env.policy,
                     actor |-> actor, intent |-> Intent, snapshot |-> ContentSeq, baseline |-> CurrentSource]
PlanKey(p) == <<p.kind, p.mode, p.from, p.version, p.cfg, p.policy, p.intent, p.snapshot, p.baseline>>
PreviewPlan(actor, expected) ==
    /\ job.phase = "IDLE" /\ expected = head.latest /\ Controller(actor, Kind)
    /\ env.ready /\ env.policy = 1
    /\ IF Kind = "REBUILD_INDEX" THEN head.active = head.desired /\ head.desired = head.latest
       ELSE Route(OldConfig, CandidateConfig) = "ASYNC"
    /\ preview = NoPreview \/ (Kind = "REBUILD_INDEX" /\ preview # PlanInput(actor))
    /\ preview' = PlanInput(actor)
    /\ audit' = Append(audit, Audit("PREVIEW", actor, 0, expected))
    /\ UNCHANGED <<head, history, delta, plan, shadow, work, job, checks, failures,
                   ticket, repairs, events, env, serving>>

AcceptPlan(actor, expected) ==
    /\ job.phase = "IDLE" /\ preview # NoPreview
    /\ Controller(actor, preview.kind) /\ preview.actor = actor
    /\ env.ready /\ env.policy = preview.policy
    /\ expected = head.latest /\ expected = preview.version /\ head.active = preview.from
    /\ preview.kind # "REBUILD_INDEX" \/ preview = PlanInput(actor) \/ Fault = "stale-rebuild-preview"
    /\ LET accepted == PlanInput(actor)
           key == PlanKey(accepted)
       IN /\ plan' = [version |-> expected + 1, from |-> accepted.from, kind |-> accepted.kind,
                       mode |-> accepted.mode, cfg |-> accepted.cfg, policy |-> accepted.policy,
                       actor |-> actor, intent |-> accepted.intent,
                       snapshot |-> accepted.snapshot, baseline |-> accepted.baseline,
                       layout |-> Layout(expected + 1), key |-> key]
          /\ head' = [head EXCEPT !.latest = expected + 1, !.desired = expected + 1,
                                    !.build = "BUILDING", !.receipt = Receipt(key, 0)]
          /\ shadow' = [shadow EXCEPT !.input = accepted.baseline]
          /\ job' = [job EXCEPT !.phase = "PLANNED", !.state = "QUEUED", !.version = 1,
                                  !.applied = accepted.snapshot]
    /\ preview' = NoPreview
    /\ events' = VersionedEvent("ACCEPT", "PLANNED")
    /\ audit' = Append(audit, Audit("ACCEPT", actor, 1, expected))
    /\ UNCHANGED <<history, delta, work, checks, failures, ticket, repairs, env, serving>>

Writer ==
    /\ (Scenario = "Online" /\ ContentSeq <= Len(WriterOps))
       \/ (Scenario = "RebuildPreview" /\ ContentSeq = 1 /\ preview # NoPreview /\ job.phase = "IDLE")
    /\ serving = head.active
    /\ LET op == WriterOps[ContentSeq]
       IN /\ history' = Append(history, [src |-> Mutate(CurrentSource, op), route |-> serving])
          /\ delta' = Append(delta, IF Fault = "log-hole" /\ op = "edit" THEN None ELSE op)
    /\ UNCHANGED <<head, preview, plan, shadow, work, job, checks, failures, ticket, repairs,
                   events, audit, env, serving>>

Claim ==
    /\ job.phase \in Stages /\ job.state = "QUEUED" /\ EligiblePlan
    /\ LET phase == IF job.phase = "PLANNED" THEN "BACKFILL" ELSE job.phase
           v == IF phase = job.phase THEN job.version ELSE job.version + 1
           l == [job |-> job.fence + 1, shard |-> job.shardFence + 1, policy |-> env.policy]
       IN /\ job' = [job EXCEPT !.phase = phase, !.state = "RUNNING", !.version = v,
                                  !.fence = l.job, !.shardFence = l.shard, !.lease = l]
          /\ events' = Append(events, SafeEvent("CLAIM", v, phase))
    /\ repairs' = IF ActiveRepairState = "ACCEPTED"
                  THEN [repairs EXCEPT ![Len(repairs)].state = "RUNNING",
                                       ![Len(repairs)].version = @ + 1]
                  ELSE repairs
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, checks, failures,
                   ticket, audit, env, serving>>

Backfill(d) ==
    /\ job.phase = "BACKFILL" /\ CanExecute /\ ~RepairInFlight /\ Unresolved = {}
    /\ work.status[d] = "pending"
    /\ LET rev == DocFor(d, plan.baseline)
           result == Materialize(d, rev, FALSE)
       IN /\ CanBuild(d, rev)
          /\ shadow' = [shadow EXCEPT !.rows[d] = result,
                                       !.receipt = IF rev = 0 THEN @ ELSE @ \cup {d}]
          /\ work' = [work EXCEPT !.status[d] = IF result = NoRow THEN "obsolete"
                                  ELSE IF result.method = "copied" THEN "reused" ELSE "done"]
    /\ events' = ProgressEvent("ITEM")
    /\ UNCHANGED <<head, history, delta, preview, plan, job, checks, failures, ticket, repairs,
                   audit, env, serving>>

DependentStage ==
    /\ job.phase = "BACKFILL" /\ CanExecute /\ Unresolved = {} /\ ~RepairInFlight
    /\ work.status["a"] \in DoneStates /\ work.status["aIndex"] = "pending"
    /\ work' = [work EXCEPT !.status["aIndex"] = "done"]
    /\ events' = ProgressEvent("DEPENDENT")
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, job, checks, failures, ticket,
                   repairs, audit, env, serving>>

StartCatchUp ==
    /\ job.phase = "BACKFILL" /\ CanExecute /\ AllDone /\ Unresolved = {}
    /\ job' = [job EXCEPT !.phase = "CATCH_UP", !.version = @ + 1]
    /\ shadow' = [shadow EXCEPT !.manual = StageView(plan.baseline)]
    /\ events' = VersionedEvent("SCANNED", "CATCH_UP")
    /\ UNCHANGED <<head, history, delta, preview, plan, work, checks, failures, ticket,
                   repairs, audit, env, serving>>

\* One transaction per change accounts for the direct target and its reverse
\* dependency. The only exceptional skip is deliberately confined to the mutant.
ApplyDelta ==
    /\ job.phase = "CATCH_UP" /\ CanExecute /\ job.applied < ContentSeq
    /\ LET next == job.applied + 1
           n == IF Fault = "log-hole" /\ delta[next] = None THEN next + 1 ELSE next
       IN /\ n <= ContentSeq /\ delta[n] # None
          /\ LET src == Mutate(shadow.input, delta[n])
                 rev == DocFor("a", src)
             IN /\ delta[n] = "edit" \/ CanBuild("a", rev)
                /\ shadow' = [shadow EXCEPT !.input = src, !.manual = StageView(src),
                              !.rows["a"] = IF delta[n] = "edit" THEN @ ELSE Materialize("a", rev, FALSE)]
          /\ job' = [job EXCEPT !.applied = n]
    /\ events' = ProgressEvent("REPLAY")
    /\ UNCHANGED <<head, history, delta, preview, plan, work, checks, failures, ticket,
                   repairs, audit, env, serving>>

MissingDelta == job.applied < ContentSeq /\ delta[job.applied + 1] = None
PrefixThrough(n) == \A i \in (plan.snapshot + 1)..n : delta[i] = WriterOps[i - 1]
IndexReady(layout, watermark) ==
    /\ job.phase = "CATCH_UP" /\ CanExecute /\ job.applied = ContentSeq /\ AllDone /\ Unresolved = {}
    /\ layout = plan.layout \/ (plan.mode = "REINDEX" /\ layout = MixedLayout)
    /\ shadow' = [shadow EXCEPT !.layout = layout]
    \* A lagging index adapter can report the previous readable watermark.
    /\ job' = [job EXCEPT !.indexed = watermark, !.phase = "VERIFYING", !.version = @ + 1]
    /\ events' = VersionedEvent("INDEX_READY", "VERIFYING")
    /\ UNCHANGED <<head, history, delta, preview, plan, work, checks, failures, ticket,
                   repairs, audit, env, serving>>

Checks == {"coverage", "sources", "continuity", "layout", "work"}
FreshLayout == shadow.layout = plan.layout /\ shadow.layout.text # head.layout.text
               /\ shadow.layout.dense # head.layout.dense /\ shadow.layout.views # head.layout.views
CheckResult(name) ==
    CASE name = "coverage" -> (\A d \in Docs : Matches(shadow.rows[d], d, CurrentSource.docs[d], plan.cfg))
      [] name = "sources" -> shadow.input = CurrentSource
                             /\ shadow.manual = ManualView(CurrentSource, plan.layout.views)
      [] name = "continuity" -> job.applied = ContentSeq /\ job.indexed = ContentSeq
                                /\ PrefixThrough(ContentSeq)
      [] name = "layout" -> IF Fault = "same-index" THEN plan.layout # head.layout ELSE FreshLayout
      [] name = "work" -> AllDone /\ Unresolved = {} /\ ~RepairInFlight
CompleteProof(p) == p # NoProof /\ DOMAIN p.results = Checks
Passed(p) == IF CompleteProof(p) THEN \A name \in Checks : p.results[name] ELSE FALSE
Verify ==
    /\ job.phase = "VERIFYING" /\ CanExecute /\ job.applied = ContentSeq
    /\ LatestCheck = NoProof \/ LatestCheck.seq # ContentSeq \/ LatestCheck.lease # job.lease
    /\ LET p == [round |-> Len(checks) + 1, seq |-> ContentSeq,
                  results |-> [name \in Checks |-> CheckResult(name)], version |-> job.version,
                  lease |-> job.lease, key |-> plan.key, layout |-> shadow.layout]
       IN /\ checks' = Append(checks, p)
          /\ job' = [job EXCEPT !.verified = IF Passed(p) THEN p.seq ELSE 0]
    /\ events' = ProgressEvent("VERIFIED")
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, failures, ticket,
                   repairs, audit, env, serving>>

DiscardProof ==
    /\ job.phase = "VERIFYING" /\ CanExecute /\ job.applied < ContentSeq
    /\ job' = [job EXCEPT !.phase = "CATCH_UP", !.verified = 0, !.version = @ + 1]
    /\ events' = VersionedEvent("STALE_PROOF", "CATCH_UP")
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, checks, failures, ticket,
                   repairs, audit, env, serving>>

BoundProof(p) ==
    IF Passed(p) THEN p.key = plan.key /\ p.layout = shadow.layout /\ p.lease = job.lease
                      /\ p.version = job.version /\ p.seq = job.verified
    ELSE FALSE
FourWatermarks == job.applied = job.verified /\ job.indexed = job.verified
                  /\ job.verified = ContentSeq
Cutover(l) ==
    /\ serving = head.active /\ job.phase = "VERIFYING" /\ EligiblePlan /\ head.build = "BUILDING"
    /\ IF Fault = "stale-lease" THEN CurrentLease(job.lease) /\ l # NoLease ELSE CurrentLease(l)
    /\ BoundProof(LatestCheck) /\ AllDone /\ Unresolved = {}
    /\ FourWatermarks \/ (Fault = "obsolete-proof" /\ job.applied = job.verified
                           /\ job.indexed = job.verified)
    /\ IF Fault = "torn-cutover"
       THEN /\ head' = [head EXCEPT !.active = plan.version, !.layout = shadow.layout]
            /\ serving' = 0 /\ env' = [env EXCEPT !.crash = "down"]
            /\ UNCHANGED <<job, events, audit>>
       ELSE /\ head' = [head EXCEPT !.active = plan.version, !.layout = shadow.layout,
                                    !.build = "ACTIVE", !.activation = Receipt(plan.key, ContentSeq)]
            /\ job' = [Retire(job) EXCEPT !.phase = "SUCCEEDED", !.state = "SUCCEEDED",
                                  !.terminalHead = ContentSeq, !.verified = job.verified]
            /\ events' = VersionedEvent("ACTIVATE", "SUCCEEDED")
            /\ audit' = Append(audit, Audit("ACTIVATE", plan.actor, job.version + 1, l.job))
            /\ serving' = plan.version /\ UNCHANGED env
    /\ UNCHANGED <<history, delta, preview, plan, shadow, work, checks, failures, ticket, repairs>>

Crash ==
    /\ Scenario = "Online" /\ env.crash = "unused" /\ job.phase = "SUCCEEDED"
    /\ serving' = 0 /\ env' = [env EXCEPT !.crash = "down"]
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   ticket, repairs, events, audit>>
Recover ==
    /\ env.crash = "down"
    /\ env' = [env EXCEPT !.crash = "recovered"] /\ serving' = head.active
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   ticket, repairs, events, audit>>

Pause(actor, expected) ==
    /\ Scenario = "Control" /\ ~env.paused /\ ~env.expired /\ job.phase \in Stages
    /\ Controller(actor, plan.kind) /\ (expected = job.version \/ Fault = "stale-cas")
    /\ job' = [Retire(job) EXCEPT !.checkpoint = job.phase, !.phase = "PAUSED", !.state = "PAUSED"]
    /\ env' = [env EXCEPT !.paused = TRUE]
    /\ events' = VersionedEvent("PAUSE", "PAUSED")
    /\ audit' = Append(audit, Audit("PAUSE", actor, job.version + 1, expected))
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, checks, failures,
                   ticket, repairs, serving>>

Resume(actor, expected) ==
    /\ job.phase = "PAUSED" /\ EligiblePlan /\ Controller(actor, plan.kind) /\ expected = job.version
    /\ LET phase == IF job.checkpoint = "VERIFYING" /\ job.applied # ContentSeq
                   THEN "CATCH_UP" ELSE job.checkpoint
       IN /\ job' = [Retire(job) EXCEPT !.phase = phase, !.state = "QUEUED", !.checkpoint = None]
          /\ events' = VersionedEvent("RESUME", phase)
    /\ audit' = Append(audit, Audit("RESUME", actor, job.version + 1, expected))
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, checks, failures,
                   ticket, repairs, env, serving>>

ExpireLease ==
    /\ Scenario = "Control" /\ CanExecute /\ ~env.paused /\ ~env.expired
    /\ job' = [Retire(job) EXCEPT !.state = "QUEUED"]
    /\ env' = [env EXCEPT !.expired = TRUE]
    /\ events' = VersionedEvent("EXPIRE", job.phase)
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, checks, failures,
                   ticket, repairs, audit, serving>>

LosePolicy ==
    /\ Scenario = "Control" /\ LiveJob /\ env.policy = 1
    /\ env' = [env EXCEPT !.policy = 2, !.ready = FALSE]
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   ticket, repairs, events, audit, serving>>

Terminalize(phase, actor, expected, replace) ==
    /\ job' = [Retire(job) EXCEPT !.phase = phase, !.state = phase, !.terminalHead = ContentSeq]
    /\ head' = [head EXCEPT !.build = phase,
                             !.desired = IF replace THEN 3 ELSE @, !.latest = IF replace THEN 3 ELSE @]
    /\ ticket' = NoTicket
    /\ repairs' = IF RepairInFlight THEN [repairs EXCEPT ![Len(repairs)].state = phase,
                                                         ![Len(repairs)].version = @ + 1] ELSE repairs
    /\ events' = VersionedEvent(phase, phase)
    /\ audit' = Append(audit, Audit(phase, actor, job.version + 1, expected))
    /\ UNCHANGED <<history, delta, preview, plan, shadow, work, checks, failures, env, serving>>

Cancel(actor, expected, replace) ==
    /\ Scenario \in {"Control", "Repair"} /\ LiveJob /\ Controller(actor, plan.kind)
    /\ expected = job.version /\ (~replace \/ (Scenario = "Control" /\ plan.kind = "CONFIG"))
    /\ Terminalize("CANCELLED", actor, expected, replace)

Fail ==
    /\ LiveJob
    /\ \/ Scenario = "Control" /\ ~env.ready
       \/ job.phase = "VERIFYING" /\ LatestCheck # NoProof /\ ~Passed(LatestCheck)
          /\ LatestCheck.seq = ContentSeq /\ LatestCheck.lease = job.lease
       \/ job.phase = "CATCH_UP" /\ MissingDelta
          /\ (Fault # "log-hole" \/ job.applied + 1 = ContentSeq)
       \/ job.phase = "BACKFILL" /\ plan.mode = "REINDEX"
          /\ (\E d \in Docs : ~CanBuild(d, DocFor(d, plan.baseline)))
    /\ Terminalize("FAILED", plan.actor, job.version, FALSE)

Failure(d, mode) == [item |-> d, mode |-> mode, state |-> "open", repair |-> 0]
RaiseFailures(example) ==
    /\ Scenario = "Repair" /\ CanExecute /\ job.phase = "BACKFILL" /\ AllDone /\ ~work.injected
    /\ LET mode == IF example = "damage" THEN "RECOMPUTE" ELSE "RECONCILE"
       IN /\ failures' = <<Failure("a", mode), Failure("b", "RETRY_ITEM")>>
          /\ shadow' = [shadow EXCEPT !.rows["b"] = NoRow,
                            !.rows["a"] = IF example = "damage"
                                           THEN [@ EXCEPT !.row.finite = FALSE] ELSE @,
                            !.receipt = IF example = "unproven" THEN @ \ {"a", "b"} ELSE @ \ {"b"}]
    /\ work' = [work EXCEPT !.status["a"] = "failed", !.status["b"] = "failed", !.injected = TRUE]
    /\ job' = [Retire(job) EXCEPT !.checkpoint = job.phase, !.phase = "REPAIR_REQUIRED",
                                 !.state = "REPAIR_REQUIRED"]
    /\ events' = VersionedEvent("ITEM_FAILED", "REPAIR_REQUIRED")
    /\ UNCHANGED <<head, history, delta, preview, plan, checks, ticket, repairs, audit, env, serving>>

Affected(ids) == {failures[id].item : id \in ids}
EligibleFailures(ids, mode) ==
    /\ ids # {} /\ ids \subseteq OpenFailures /\ Cardinality(ids) <= 100 /\ mode \in Modes
    /\ \A id \in ids : failures[id].mode = mode /\ work.status[failures[id].item] = "failed"
                         /\ CurrentSource.docs[failures[id].item] = plan.baseline.docs[failures[id].item]
    /\ mode # "RECOMPUTE" \/ plan.mode # "REINDEX"
MakeTicket(actor, ids, mode) == [owner |-> actor, job |-> JobId, ids |-> ids, mode |-> mode,
    target |-> head.desired, key |-> plan.key, policy |-> env.policy, fence |-> job.fence,
    version |-> job.version, facts |-> {failures[id] : id \in ids}, deadline |-> env.now + 1]

PreviewRepair(actor, ids, mode) ==
    /\ job.phase = "REPAIR_REQUIRED" /\ EligiblePlan /\ Controller(actor, plan.kind)
    /\ EligibleFailures(ids, mode) /\ ticket = NoTicket
    /\ ticket' = MakeTicket(actor, ids, mode)
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   repairs, events, audit, env, serving>>

\* One tick can invalidate a ticket, after which another preview is possible.
ExpireTicket ==
    /\ ticket # NoTicket /\ env.now = 1
    /\ env' = [env EXCEPT !.now = ticket.deadline]
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   ticket, repairs, events, audit, serving>>

DropExpiredTicket ==
    /\ ticket # NoTicket /\ env.now >= ticket.deadline
    /\ ticket' = NoTicket
    /\ UNCHANGED <<head, history, delta, preview, plan, shadow, work, job, checks, failures,
                   repairs, events, audit, env, serving>>

ApplyRepair(actor, ids, mode, expected) ==
    /\ job.phase = "REPAIR_REQUIRED" /\ EligiblePlan /\ Controller(actor, plan.kind)
    /\ EligibleFailures(ids, mode) /\ ticket # NoTicket
    /\ env.now < ticket.deadline \/ Fault = "expired-ticket"
    /\ expected = job.version /\ ticket = [MakeTicket(actor, ids, mode) EXCEPT !.deadline = ticket.deadline]
    /\ LET selected == IF Fault = "repair-scope" THEN OpenFailures ELSE ids
           id == Len(repairs) + 1
           reset == IF mode = "RECOMPUTE" /\ "a" \in Affected(ids) THEN {"aIndex"} ELSE {}
       IN /\ repairs' = Append(repairs, [id |-> id, version |-> 2, state |-> "ACCEPTED",
                                         owner |-> actor, ids |-> ids, mode |-> mode,
                                         acceptedVersion |-> job.version + 1, ticket |-> ticket])
          /\ failures' = [n \in Positions(failures) |-> IF n \in selected
                           THEN [failures[n] EXCEPT !.state = "inflight", !.repair = id]
                           ELSE failures[n]]
          /\ work' = [work EXCEPT !.status = [i \in Items |-> IF i \in Affected(selected) \cup reset
                                                              THEN "pending" ELSE work.status[i]]]
          /\ shadow' = IF mode = "RECOMPUTE" THEN [shadow EXCEPT !.receipt = @ \ Affected(ids),
                            !.rows = [d \in Docs |-> IF d \in Affected(ids) THEN NoRow ELSE shadow.rows[d]]]
                       ELSE shadow
    /\ ticket' = NoTicket
    /\ job' = [Retire(job) EXCEPT !.phase = job.checkpoint, !.state = "QUEUED"]
    /\ events' = VersionedEvent("REPAIR_ACCEPT", job.checkpoint)
    /\ audit' = Append(audit, Audit("REPAIR_ACCEPT", actor, job.version + 1, expected))
    /\ UNCHANGED <<head, history, delta, preview, plan, checks, env, serving>>

RecoveryProven(ids) ==
    /\ PrefixThrough(job.applied) /\ history[job.applied].src = shadow.input
    /\ \A d \in Affected(ids) : d \in shadow.receipt
                              /\ Matches(shadow.rows[d], d, CurrentSource.docs[d], plan.cfg)

FinishRepair ==
    /\ CanExecute /\ ActiveRepairState = "RUNNING"
    /\ LET id == Len(repairs)
           r == repairs[id]
           ds == Affected(r.ids)
           ok == r.mode # "RECONCILE" \/ RecoveryProven(r.ids)
           pending == ~ok \/ Unresolved \ r.ids # {}
           phase == IF pending THEN "REPAIR_REQUIRED" ELSE job.phase
           updated == [n \in Positions(failures) |-> IF n \in r.ids
                       THEN [failures[n] EXCEPT !.state = IF ok THEN "resolved" ELSE "superseded"]
                       ELSE failures[n]]
       IN /\ repairs' = [repairs EXCEPT ![id].state = IF ok THEN "SUCCEEDED" ELSE "FAILED",
                                        ![id].version = @ + 1]
          /\ failures' = IF ok THEN updated ELSE Append(updated, Failure("a", "RECOMPUTE"))
          /\ LET replacement(d) == IF r.mode = "RECONCILE" THEN shadow.rows[d]
                                    ELSE Materialize(d, CurrentSource.docs[d], r.mode = "RECOMPUTE")
             IN /\ shadow' = IF ok THEN [shadow EXCEPT !.rows = [d \in Docs |-> IF d \in ds
                                       THEN replacement(d) ELSE shadow.rows[d]], !.receipt = @ \cup ds]
                             ELSE shadow
                /\ work' = [work EXCEPT !.status = [i \in Items |-> IF i \notin ds THEN work.status[i]
                            ELSE IF ~ok THEN "failed"
                            ELSE IF replacement(i).method = "copied" THEN "reused" ELSE "done"]]
          /\ job' = IF pending THEN [Retire(job) EXCEPT !.phase = phase, !.state = phase]
                    ELSE [job EXCEPT !.checkpoint = None]
          /\ events' = Append(events, SafeEvent("REPAIR_FINISH", job'.version, phase))
    /\ UNCHANGED <<head, history, delta, preview, plan, checks, ticket, audit, env, serving>>

Next ==
    \/ (\E actor \in IF Kind = "REBUILD_INDEX" THEN {"operator", "manager", "delegate"}
                    ELSE {"operator"} : PreviewPlan(actor, head.latest) \/ AcceptPlan(actor, head.latest))
    \/ Writer \/ Claim \/ (\E d \in Docs : Backfill(d)) \/ DependentStage \/ StartCatchUp
    \/ ApplyDelta \/ (\E layout \in {Layout(2), MixedLayout},
                        watermark \in {job.applied, Max(0, job.applied - 1)} : IndexReady(layout, watermark))
    \/ Verify \/ DiscardProof \/ Fail \/ (\E l \in {job.lease, job.lastLease} : Cutover(l))
    \/ Crash \/ Recover
    \/ (\E expected \in {job.version, job.version - 1} : Pause("operator", expected))
    \/ Resume("operator", job.version) \/ ExpireLease \/ LosePolicy
    \/ (\E replace \in BOOLEAN : Cancel("operator", job.version, replace))
    \/ (\E example \in {"damage", "proven", "unproven"} : RaiseFailures(example))
    \/ (\E ids \in SUBSET OpenFailures, mode \in Modes :
         PreviewRepair("operator", ids, mode) \/ ApplyRepair("operator", ids, mode, job.version))
    \/ ExpireTicket \/ DropExpiredTicket \/ FinishRepair

Spec == Init /\ [][Next]_vars
\* No fairness: failures can stop, and a passed check is evidence at its recorded
\* watermark, not an ongoing scan. Scenarios separate online writes from control
\* races and repair to avoid multiplying independent schedules. One shard, three
\* baseline items, two failed items, and at most one failed reconciliation.
\* Adapters (physical queries/model, gate, archival log, real time) are symbolic.

\* Management projections on one committed snapshot. The bounded write scenarios
\* here all persist a KB plan; MigrationReads exercises the read lifecycle for
\* both target types using the same authority and event-window operators.
Snapshot == [job |-> JobId, version |-> job.version, phase |-> job.phase, from |-> plan.from,
             target |-> plan.version, total |-> Cardinality(Items),
             done |-> Cardinality({i \in Items : work.status[i] \in DoneStates}),
             reused |-> Cardinality({i \in Items : work.status[i] = "reused"}),
             failed |-> Cardinality({i \in Items : work.status[i] = "failed"}),
             headSeq |-> IF job.phase \in TerminalStates THEN job.terminalHead ELSE ContentSeq,
             applied |-> job.applied, snapshotSeq |-> plan.snapshot, lastEventSeq |-> Len(events)]
ResolvedTarget == IF plan.version # 0 THEN "kb" ELSE None
ReadGrants == {<<actor, "kb.manage", "kb">> : actor \in {"operator", "manager", "delegate"}}
GetMigration(actor) == IF Observation!CanObserve(ReadGrants, actor, ResolvedTarget)
                       THEN Snapshot ELSE NoResponse
ListMigrations(actor, target, phase) ==
    IF target = ResolvedTarget /\ GetMigration(actor) # NoResponse /\ phase \in {None, job.phase}
    THEN <<Snapshot>> ELSE <<>>
ListMigrationShards(actor) ==
    IF GetMigration(actor) # NoResponse THEN <<[shard |-> 1, total |-> Snapshot.total,
                                         done |-> Snapshot.done, reused |-> Snapshot.reused,
                                         failed |-> Snapshot.failed]>> ELSE <<>>

RetentionFloor == Max(0, Len(events) - 2)
ListMigrationEvents(actor, after, limit) ==
    IF GetMigration(actor) = NoResponse THEN NoResponse ELSE
    Observation!EventWindow(events, job.phase \in TerminalStates, RetentionFloor, after, limit)

GetMigrationChecks(actor, round) ==
    IF GetMigration(actor) = NoResponse THEN NoResponse ELSE
    LET p == IF round = 0 THEN LatestCheck ELSE IF round \in Positions(checks) THEN checks[round] ELSE NoProof
        names == DOMAIN p.results
    IN [round |-> p.round, complete |-> CompleteProof(p), passed |-> Passed(p),
        items |-> { [name |-> name, status |-> IF p.results[name] THEN "PASS" ELSE "FAIL",
                     checkedSeq |-> p.seq] : name \in names }]
GetRepair(actor, id) ==
    IF GetMigration(actor) # NoResponse /\ id \in Positions(repairs)
    THEN [id |-> id, version |-> repairs[id].version, jobVersion |-> repairs[id].acceptedVersion,
          ids |-> repairs[id].ids, mode |-> repairs[id].mode, state |-> repairs[id].state] ELSE NoResponse
\* An authorized replay of the same original request returns the accepted receipt
\* before rechecking ticket use; it is not another ApplyRepair transition.
RepairReplay(actor, id, presented) ==
    IF GetRepair(actor, id) # NoResponse
    THEN IF Controller(actor, plan.kind) /\ actor = repairs[id].owner /\ presented = repairs[id].ticket
         THEN [id |-> id, state |-> "ACCEPTED", version |-> 2,
                jobVersion |-> repairs[id].acceptedVersion] ELSE NoResponse
    ELSE NoResponse

SnapshotFromOneSource ==
    IF plan.version = 0 THEN TRUE ELSE
    /\ plan.baseline = history[plan.snapshot].src
    /\ plan.from = 1 /\ plan.kind = Kind /\ plan.cfg = CandidateConfig /\ plan.mode = Mode
    /\ plan.intent = Intent /\ head.receipt = Receipt(plan.key, 0)
    /\ Controller(plan.actor, plan.kind)
    /\ \E i \in Positions(audit) : audit[i].kind = "ACCEPT" /\ audit[i].intent = plan.intent
    /\ IF plan.kind = "REBUILD_INDEX" THEN plan.cfg = OldConfig /\ plan.layout # Layout(plan.from)
       ELSE Route(OldConfig, plan.cfg) = "ASYNC"

ContinuousReplay == job.applied = 0 \/ (PrefixThrough(job.applied) /\ shadow.input = history[job.applied].src)
OnlyCompatibleCopies ==
    IF plan.version = 0 THEN TRUE ELSE
    \A d \in Docs : IF shadow.rows[d] = NoRow THEN TRUE ELSE
       IF shadow.rows[d].method # "copied" THEN plan.mode # "REINDEX" ELSE
       LET actual == shadow.rows[d].row IN
       /\ plan.mode # "RECOMPUTE" /\ OldConfig.profile = plan.cfg.profile
       /\ IF \E id \in Unresolved : failures[id].item = d THEN TRUE ELSE
          actual = Cached(d, actual.rev) /\ actual = Row(d, actual.rev, plan.cfg.profile)

DurableActivation ==
    /\ (head.active = 2) = (job.phase = "SUCCEEDED")
    /\ (head.active = 2) = (job.state = "SUCCEEDED")
    /\ (head.active = 2) = (head.build = "ACTIVE")
    /\ (head.active = 2) = (head.activation # NoReceipt)
    /\ (head.active = 2) = (\E i \in Positions(events) : events[i].kind = "ACTIVATE")
    /\ (head.active = 2) = (\E i \in Positions(audit) : audit[i].kind = "ACTIVATE")
    /\ serving \in {0, head.active}
    /\ IF head.active = 2 THEN
       /\ head.activation = Receipt(plan.key, job.terminalHead) /\ head.receipt = Receipt(plan.key, 0)
       /\ events[Len(events)].phase = "SUCCEEDED" /\ events[Len(events)].version = job.version
       /\ audit[Len(audit)].version = job.version /\ job.lease = NoLease
       ELSE TRUE

AppliedCurrentProof == [][(head.active' # head.active) =>
    (FourWatermarks /\ LatestCheck.seq = ContentSeq /\ Passed(LatestCheck)
     /\ LatestCheck.key = plan.key /\ LatestCheck.version = job.version
     /\ head.active = plan.from /\ head.desired = plan.version /\ head.latest = plan.version
     /\ env.policy = plan.policy /\ env.ready /\ Unresolved = {} /\ AllDone)]_vars
ActivationHasCurrentLease == [][(head.active' # head.active /\ Len(audit') > Len(audit)) =>
    (CurrentLease(job.lease) /\ audit'[Len(audit')].expected = job.lease.job)]_vars
ActivatedIndependentLayout == [][(head.active' # head.active) =>
    (FreshLayout /\ head'.layout = shadow.layout
     /\ shadow.manual = ManualView(CurrentSource, plan.layout.views)
     /\ \A d \in Docs : Matches(shadow.rows[d], d, CurrentSource.docs[d], plan.cfg))]_vars
WritersFollowActive == [][(Len(history') > Len(history)) =>
    (serving = head.active /\ history'[Len(history')].route = head.active)]_vars

CASControls == [][(Len(audit') > Len(audit) /\
                   audit'[Len(audit')].kind \in {"PAUSE", "RESUME", "CANCELLED", "REPAIR_ACCEPT"}) =>
    (audit'[Len(audit')].expected = job.version /\ job'.version = job.version + 1
     /\ job'.fence > job.fence /\ job'.lease = NoLease)]_vars
RepairOnlySelected == [][(Len(repairs') > Len(repairs)) =>
    LET r == repairs'[Len(repairs')]
        reset == IF r.mode = "RECOMPUTE" /\ "a" \in Affected(r.ids) THEN {"aIndex"} ELSE {}
    IN /\ ticket # NoTicket /\ ticket' = NoTicket /\ r.ticket = ticket
       /\ r.ids = ticket.ids /\ r.ids \subseteq OpenFailures /\ r.acceptedVersion = ticket.version + 1
       /\ \A id \in Positions(failures) : IF id \in r.ids THEN
            failures'[id] = [failures[id] EXCEPT !.state = "inflight", !.repair = r.id]
            ELSE failures'[id] = failures[id]
       /\ \A i \in Items : work'.status[i] = (IF i \in Affected(r.ids) \cup reset THEN "pending"
                                              ELSE work.status[i])]_vars

RepairUsesFreshTicket == [][(Len(repairs') > Len(repairs)) =>
    LET r == repairs'[Len(repairs')]
    IN /\ env.now < r.ticket.deadline /\ r.ticket.owner = r.owner
       /\ r.ticket.policy = env.policy /\ r.ticket.target = head.desired /\ r.ticket.key = plan.key
       /\ r.ticket.version = job.version /\ r.ticket.fence = job.fence
       /\ \A i \in Positions(repairs) : repairs[i].ticket # r.ticket]_vars

RebuildMatchesPreview == [][(plan.version = 0 /\ plan'.version > 0 /\ plan'.kind = "REBUILD_INDEX") =>
    (preview # NoPreview /\ preview.actor = plan'.actor /\ preview.snapshot = ContentSeq
     /\ preview.baseline = CurrentSource /\ plan'.key = PlanKey(preview))]_vars

UnselectedFailuresBlock ==
    (job.phase \in {"CATCH_UP", "VERIFYING", "SUCCEEDED"}) => Unresolved = {}
RepairResolvesWithEvidence == [][(\E id \in Unresolved : failures'[id].state = "resolved") =>
    (ActiveRepairState = "RUNNING" /\ CurrentLease(job.lease)
     /\ \A id \in Unresolved : failures'[id].state = "resolved" =>
         (id \in RepairIds /\ Matches(shadow'.rows[failures[id].item], failures[id].item,
                          CurrentSource.docs[failures[id].item], plan.cfg)
          /\ failures[id].item \in shadow'.receipt))]_vars

TimelineAndProgress ==
    IF plan.version = 0 THEN events = <<>> ELSE
    /\ \A i \in Positions(events) : events[i].seq = i /\ events[i].version <= job.version
                            /\ (i > 1 => events[i-1].version <= events[i].version)
    /\ Snapshot.lastEventSeq = Len(events) /\ Snapshot.reused <= Snapshot.done
    /\ Snapshot.done + Snapshot.failed <= Snapshot.total /\ Snapshot.applied <= Snapshot.headSeq
    /\ LET reset == ListMigrationEvents("operator", Len(events) + 1, 1)
           fresh == ListMigrationEvents("operator", Snapshot.lastEventSeq, 1)
           previous == ListMigrationEvents("operator", Len(events) - 1, 1)
           old == ListMigrationEvents("operator", RetentionFloor - 1, 1)
       IN reset.resetRequired /\ reset.items = <<>> /\ ~fresh.resetRequired /\ fresh.items = <<>>
          /\ fresh.nextAfterSeq = Snapshot.lastEventSeq /\ previous.items = <<events[Len(events)]>>
          /\ (RetentionFloor > 0 => old.resetRequired /\ old.items = <<>>)
          /\ ListMigrationEvents("reader", 0, 1) = NoResponse

ManagementProjections ==
    IF plan.version = 0 THEN TRUE ELSE
    /\ GetMigration("reader") = NoResponse /\ ListMigrations("operator", "other", None) = <<>>
    /\ GetMigrationChecks("reader", 0) = NoResponse
    /\ LET latest == GetMigrationChecks("operator", 0)
       IN /\ latest.round = Len(checks) /\ latest.complete = (Len(checks) > 0)
          /\ \A item \in latest.items : item.checkedSeq = LatestCheck.seq
                                          /\ DOMAIN item = {"name", "status", "checkedSeq"}
    /\ \A id \in Positions(repairs) :
        GetRepair("operator", id).jobVersion = repairs[id].ticket.version + 1
        /\ RepairReplay("operator", id, repairs[id].ticket).state = "ACCEPTED"

NoOnlineCutover == [](~(plan.version = 2 /\ plan.snapshot = 1 /\ head.active = 2
                         /\ job.terminalHead = 4 /\ Len(checks) >= 2))
NoWithdrawalReplay == [](~(job.phase = "VERIFYING" /\ plan.snapshot = 1 /\ job.applied = 3
                            /\ shadow.rows["a"] = NoRow /\ shadow.manual = NoView))
NoReindexCutover == [](~(head.active = 2 /\ plan.mode = "REINDEX"
                          /\ \A d \in Docs : shadow.rows[d].method = "copied"))
NoBadReindexFailure == [](~(job.phase = "FAILED" /\ plan.mode = "REINDEX" /\ env.badCache
                            /\ head.active = 1 /\ shadow.rows["a"] = NoRow))
NoRebuildRepreview == [](~(head.active = 2 /\ plan.mode = "REINDEX" /\ plan.snapshot = 2
                           /\ audit[1].kind = "PREVIEW" /\ audit[2].kind = "PREVIEW"
                           /\ shadow.manual.edit = 2))
NoRecomputeCutover == [](~(head.active = 2 /\ plan.mode = "RECOMPUTE"
                             /\ \A d \in Docs : shadow.rows[d].method = "encoded"))
NoRecoveredCutover == [](~(serving = 2 /\ env.crash = "recovered" /\ head.activation # NoReceipt))
NoResumedCutover == [](~(head.active = 2 /\ Len(checks) >= 2
    /\ \E i \in Positions(audit) : audit[i].kind = "PAUSE" /\ audit[i].version = checks[1].version + 1))
NoRetriedItem == [](~(ActiveRepairState = "SUCCEEDED" /\ repairs[Len(repairs)].mode = "RETRY_ITEM"
                       /\ job.phase = "REPAIR_REQUIRED" /\ Unresolved # {}))
NoRecomputedItem == [](~(ActiveRepairState = "SUCCEEDED" /\ repairs[Len(repairs)].mode = "RECOMPUTE"
                         /\ shadow.rows["a"].method = "encoded" /\ work.status["aIndex"] = "pending"))
NoReconciledItem == [](~(ActiveRepairState = "SUCCEEDED" /\ repairs[Len(repairs)].mode = "RECONCILE"
                         /\ failures[1].state = "resolved"))
NoUnprovenRepairFailure == [](~(ActiveRepairState = "FAILED" /\ Len(failures) = 3 /\ 3 \in OpenFailures))
NoRepairedCutover == [](~(head.active = 2 /\ Len(repairs) = 2 /\ work.injected))
NoReplacementFence == [](~(head.active = 1 /\ head.desired = 3 /\ job.phase = "CANCELLED"
                              /\ job.lease = NoLease /\ job.lastLease # NoLease))
NoCancelledRepair == [](~(job.phase = "CANCELLED" /\ ActiveRepairState = "CANCELLED"
                            /\ ticket = NoTicket /\ job.lease = NoLease /\ head.active = 1))
=============================================================================
