---------------------------- MODULE JobScheduler ----------------------------
EXTENDS Naturals, FiniteSets, Sequences

\* System architecture §17; Business contract §5; Operations §§02–03;
\* content.proto JobService; Module interfaces (Admission, Queue, MigrationLedger).
\* Scope: write-primary scheduler transactions, not migration cutover/repair,
\* disaster recovery, upgrade, provider billing, or physical search indexes.
CONSTANTS Scenario, MaxClock, MaxAttempts, OrdinaryCapacity, Fault

Index == 1
Import == 2
Bulk == 3
Purge == 4
Memory == 5
RetryA == 6
RetryB == 7
Roots == {Index, Import, Bulk, Purge, Memory}
Successors == {RetryA, RetryB}
JobIds == Roots \cup Successors
Root(j) == IF j \in Successors THEN Index ELSE j
Kind(j) == CASE Root(j) = Index -> "INDEX"
              [] j = Import -> "IMPORT"
              [] j = Bulk -> "CONFIG"
              [] j = Purge -> "CLEANUP"
              [] j = Memory -> "MEMORY"
Owner(j) == IF j \in {Import, Bulk} THEN "bob" ELSE "alice"
KB(j) == CASE j = Import -> "B" [] j = Memory -> "" [] OTHER -> "A"
Pool(j) == CASE j = Bulk -> "isolated" [] j = Purge -> "safety" [] OTHER -> "ordinary"
Workers == {"worker-a", "worker-b"}
Processes == {"up", "down", "restarted"}
Lanes == {"ordinary", "isolated", "safety"}
Waiting == {"QUEUED", "RETRY_WAIT"}
Parked == {"PAUSED", "REPAIR_REQUIRED"}
Terminal == {"SUCCEEDED", "FAILED", "CANCELLED"}
Active == Waiting \cup Parked \cup {"RUNNING"}
States == Active \cup Terminal \cup {"ABSENT"}
TempFailures == {"transient", "lease-expired"}
FailureCodes == TempFailures \cup {"none", "permanent", "deadline"}
LeaseSpan == 3
ShardSpan == 2
JobBudget == 5
EmptyLease == [worker |-> "", until |-> 0, process |-> "down"]
InitialTarget == [generation |-> 1, inputVersion |-> 1]
EmptyResult == [job |-> 0, jobWorker |-> "", jobFence |-> 0, shardWorker |-> "",
                shardFence |-> 0, process |-> "down", target |-> InitialTarget]
NoDraftRef == [documentId |-> "", revision |-> 0]
ImportedDraft == [documentId |-> "imported-document", revision |-> 1]
EmptyCancel == [actor |-> "", expected |-> 0]
RetryContext(actor, delegation) == [actor |-> actor, delegation |-> delegation]
NoRetryContext == RetryContext("", "")
RetryContexts == {RetryContext("alice", "direct"), RetryContext("alice", "delegated"), RetryContext("admin", "direct")}
EmptyRow == [state |-> "ABSENT", version |-> 0, attempts |-> 0,
             fence |-> 0, shardFence |-> 0, lease |-> EmptyLease, shard |-> EmptyLease,
             target |-> InitialTarget, created |-> 0, deadline |-> 0, due |-> 0,
             failure |-> "none", retryable |-> FALSE, parent |-> 0, retryKey |-> 0, retryContext |-> NoRetryContext,
             cancel |-> EmptyCancel, result |-> EmptyResult, draftRef |-> NoDraftRef, completed |-> 0]

VARIABLES now, process, jobs, admitted, generation, inputVersion,
          sourceAvailable, dependencyUp, tombstone, held, interactive,
          issued, replayed, rejected
vars == <<now, process, jobs, admitted, generation, inputVersion,
          sourceAvailable, dependencyUp, tombstone, held, interactive,
          issued, replayed, rejected>>

\* jobs, admitted (business transaction markers), target versions and tombstone
\* are durable. held/interactive are execution permits, not admission slots.
\* issued represents envelopes outside the process, including delayed returns.
\* replayed/rejected mark bounded observations of internal acknowledgements.
Target(j) == IF Root(j) = Index
             THEN [generation |-> generation, inputVersion |-> inputVersion]
             ELSE InitialTarget
\* Each scenario varies one job's input grant; unrelated jobs stay independently readable.
RestrictedInput == IF Scenario = "import-read" THEN Import ELSE Index
SourceCurrent(j) == Root(j) # RestrictedInput \/ sourceAvailable
InputsCurrent(j) == jobs[j].target = Target(j) /\ SourceCurrent(j)
DependenciesReady(j) == Root(j) # Index \/ dependencyUp
Online == process # "down"
Row(target, at, predecessor, key) ==
    [EmptyRow EXCEPT !.state = "QUEUED", !.version = 1,
        !.target = target, !.created = at, !.deadline = at + JobBudget,
        !.due = at, !.parent = predecessor, !.retryKey = key]
Seed(j) ==
    \* Durable terminal snapshots for the read-only scenario. ID 2 is newer,
    \* and IDs 1, 3, 4 and 5 are tied, so both sort keys are exercised.
    LET at == IF j = Import THEN 1 ELSE 0 IN
    [Row(InitialTarget, at, 0, 0) EXCEPT !.state = "FAILED", !.version = 3,
        !.attempts = 1, !.fence = 1, !.shardFence = 2, !.failure = "permanent"]

Init ==
    /\ now = IF Scenario = "reads" THEN 1 ELSE 0
    /\ process = "up"
    /\ jobs = [j \in JobIds |-> IF Scenario = "reads" /\ j \in Roots
                               THEN Seed(j) ELSE EmptyRow]
    /\ admitted = IF Scenario = "reads" THEN Roots ELSE {}
    /\ generation = 1 /\ inputVersion = 1
    /\ sourceAvailable = TRUE /\ dependencyUp = TRUE
    /\ tombstone = (Scenario = "reads")
    /\ held = {} /\ interactive = FALSE
    /\ issued = {} /\ replayed = {} /\ rejected = {}

\* The ordinary admission limit bounds durable nonterminal reservations,
\* including running/backoff work, so an internal retry never overbooks the
\* queue. It is deliberately conservative, not an execution permit. Isolated
\* CONFIG and the safety deletion intent own separate singleton admission slots.
OrdinaryOutstanding == {j \in JobIds : Pool(j) = "ordinary" /\ jobs[j].state \in Active}
HasAdmission(j) == Pool(j) # "ordinary" \/ Cardinality(OrdinaryOutstanding) < OrdinaryCapacity
LaneFree(j) == ~\E h \in held : Pool(h) = Pool(j)
Submit(j) ==
    /\ Online /\ jobs[j].state = "ABSENT" /\ SourceCurrent(j)
    /\ (Fault = "overbook-queue" \/ HasAdmission(j))
    /\ jobs' = [jobs EXCEPT ![j] = Row(Target(j), now, 0, 0)]
    /\ admitted' = admitted \cup {j}
    /\ tombstone' = (tombstone \/ j = Purge)
    /\ UNCHANGED <<now, process, generation, inputVersion, sourceAvailable,
                   dependencyUp, held, interactive, issued, replayed, rejected>>

Lease(worker, span) == [worker |-> worker, until |-> now + span, process |-> process]
Stamp(j, r) == [job |-> j, jobWorker |-> r.lease.worker, jobFence |-> r.fence,
                shardWorker |-> r.shard.worker, shardFence |-> r.shardFence,
                process |-> process, target |-> r.target]
Claim(j, worker) ==
    LET r == jobs[j]
        claimed == [r EXCEPT !.state = "RUNNING", !.version = @ + 1, !.failure = "none",
                        !.attempts = @ + 1, !.fence = @ + 1,
                        !.shardFence = 2 * (r.fence + 1),
                        !.lease = Lease(worker, LeaseSpan), !.shard = Lease(worker, ShardSpan)]
    IN /\ Online /\ LaneFree(j) /\ InputsCurrent(j) /\ DependenciesReady(j)
       /\ r.state \in Waiting /\ r.due <= now /\ now < r.deadline
       /\ r.attempts < MaxAttempts
       /\ jobs' = [jobs EXCEPT ![j] = claimed]
       /\ held' = held \cup {j}
       \* Work starts outside the claim transaction; its result may return later.
       /\ issued' = issued \cup {Stamp(j, claimed)}
       /\ UNCHANGED <<now, process, admitted, generation, inputVersion,
                      sourceAvailable, dependencyUp, tombstone, interactive, replayed, rejected>>

LiveJob(j, s) ==
    LET r == jobs[j] IN
    /\ s.job = j /\ Online /\ r.state = "RUNNING" /\ j \in held
    /\ s.process = process /\ r.lease.process = process
    /\ s.jobWorker = r.lease.worker /\ s.jobFence = r.fence
    /\ now < r.lease.until /\ now < r.deadline
LiveShard(j, s) ==
    LET r == jobs[j] IN
    /\ s.shardWorker = r.shard.worker /\ s.shardFence = r.shardFence
    /\ r.shard.process = process /\ now < r.shard.until

Renew(j, s) ==
    /\ LiveJob(j, s) /\ LiveShard(j, s)
    /\ now + LeaseSpan > jobs[j].lease.until
    /\ jobs' = [jobs EXCEPT ![j].lease.until = now + LeaseSpan,
                            ![j].shard.until = now + ShardSpan]
    /\ UNCHANGED <<now, process, admitted, generation, inputVersion,
                   sourceAvailable, dependencyUp, tombstone, held, interactive,
                   issued, replayed, rejected>>

\* One independently timed-out shard can change owner under the same job lease.
\* A later job claim always allocates a higher shard fence as well.
ReclaimShard(j, s, worker) ==
    LET r == jobs[j]
        next == [r EXCEPT !.shardFence = @ + 1, !.shard = Lease(worker, ShardSpan)]
    IN /\ LiveJob(j, s) /\ r.shard.until <= now
       /\ r.shardFence = 2 * r.fence /\ worker # r.shard.worker
       /\ InputsCurrent(j) /\ DependenciesReady(j)
       /\ jobs' = [jobs EXCEPT ![j] = next]
       /\ issued' = issued \cup {Stamp(j, next)}
       /\ UNCHANGED <<now, process, admitted, generation, inputVersion,
                      sourceAvailable, dependencyUp, tombstone, held, interactive, replayed, rejected>>

CanCommit(j, s) ==
    /\ IF Fault = "stale-job" /\ s.jobFence < jobs[j].fence
       THEN jobs[j].state = "RUNNING" /\ j \in held
       ELSE LiveJob(j, s) /\ (LiveShard(j, s) \/
                             (Fault = "stale-shard" /\ s.shardFence < jobs[j].shardFence))
    /\ s.target = jobs[j].target
    /\ (Fault = "stale-generation" \/ s.target.generation = Target(j).generation)
    /\ (Fault = "stale-input" \/ s.target.inputVersion = Target(j).inputVersion)
    /\ SourceCurrent(j) /\ DependenciesReady(j)

Leave(r, state) == [r EXCEPT !.state = state, !.version = @ + 1,
                             !.lease = EmptyLease, !.shard = EmptyLease]
CommitResult(j, s) ==
    /\ CanCommit(j, s) /\ jobs[j].result = EmptyResult
    /\ jobs' = [jobs EXCEPT ![j] = [Leave(@, "SUCCEEDED") EXCEPT
                                   !.result = s, !.completed = @ + 1,
                                   !.draftRef = IF j = Import THEN ImportedDraft ELSE NoDraftRef]]
    /\ held' = held \ {j}
    /\ UNCHANGED <<now, process, admitted, generation, inputVersion,
                   sourceAvailable, dependencyUp, tombstone, interactive, issued, replayed, rejected>>

\* Exact committed envelope replay reads the receipt even if no lease remains;
\* it neither publishes again nor accepts another envelope for the same item.
ReplayResult(j, s) ==
    /\ Online /\ jobs[j].result = s /\ j \notin replayed
    /\ replayed' = replayed \cup {j}
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion,
                   sourceAvailable, dependencyUp, tombstone, held, interactive, issued, rejected>>
RejectResult(j, s) ==
    /\ Online /\ jobs[j].result # s /\ ~CanCommit(j, s) /\ j \notin rejected
    /\ rejected' = rejected \cup {j}
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion,
                   sourceAvailable, dependencyUp, tombstone, held, interactive, issued, replayed>>

Fail(j, reason) ==
    LET r == jobs[j]
        due == IF reason = "lease-expired" THEN now ELSE now + 1
        transient == reason \in TempFailures
        retry == transient /\ r.attempts < MaxAttempts /\ due < r.deadline
    IN /\ jobs' = [jobs EXCEPT ![j] =
                    [Leave(r, IF retry THEN "RETRY_WAIT" ELSE "FAILED") EXCEPT
                        !.due = due, !.failure = reason, !.retryable = transient /\ ~retry]]
       /\ held' = IF Fault = "leak-permit" THEN held ELSE held \ {j}
       /\ tombstone' = IF Fault = "cleanup-resurrection" /\ j = Purge
                        THEN FALSE ELSE tombstone
       /\ UNCHANGED <<now, process, admitted, generation, inputVersion, sourceAvailable,
                      dependencyUp, interactive, issued, replayed, rejected>>
WorkerFailure(j, s, reason) == LiveJob(j, s) /\ LiveShard(j, s) /\ Fail(j, reason)
ExpireLease(j) ==
    /\ Online /\ jobs[j].state = "RUNNING" /\ jobs[j].lease.until <= now
    /\ now < jobs[j].deadline /\ Fail(j, "lease-expired")
ExpireBudget(j) ==
    /\ Online /\ jobs[j].state \in Waiting \cup {"RUNNING"}
    /\ jobs[j].deadline <= now /\ Fail(j, "deadline")

\* Only the surrounding migration/repair protocol can resume a parked CONFIG.
ParkConfig(s, state) ==
    /\ LiveJob(Bulk, s) /\ LiveShard(Bulk, s)
    /\ jobs' = [jobs EXCEPT ![Bulk] = [Leave(@, state) EXCEPT !.fence = @ + 1]]
    /\ held' = held \ {Bulk}
    /\ UNCHANGED <<now, process, admitted, generation, inputVersion,
                   sourceAvailable, dependencyUp, tombstone, interactive, issued, replayed, rejected>>

Manages(actor, kb) == (actor = "admin" /\ kb = "A") \/ (actor = "b-admin" /\ kb = "B")
\* Fixed trusted grants: original operator and actual library manager have
\* the associated action, subject to the current source check. The safety
\* status exception is host-vetted for Alice, not a library ACL grant.
CanOperate(actor, j) ==
    (actor = Owner(j) \/ Manages(actor, KB(j))) /\ SourceCurrent(j)
Versions(j) == {jobs[j].version, jobs[j].version - 1} \ {0}

\* JobService.CancelJob: the short transaction races CommitResult, not the
\* external computation. Both recheck RUNNING/nonterminal at the write point.
CancelJob(actor, j, expected) ==
    LET r == jobs[j] IN
    /\ Online /\ CanOperate(actor, j) /\ (Fault = "cancel-cleanup" \/ j # Purge) /\ r.state \in Active
    /\ (Fault = "cancel-version" \/ expected = r.version)
    /\ jobs' = [jobs EXCEPT ![j] = [Leave(r, "CANCELLED") EXCEPT
                !.fence = @ + 1, !.cancel = [actor |-> actor, expected |-> expected]]]
    /\ held' = held \ {j}
    /\ UNCHANGED <<now, process, admitted, generation, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, interactive, issued, replayed, rejected>>

Children(j) == {c \in JobIds : jobs[c].parent = j}
\* JobService.RetryJob: atomically reserve ordinary queue capacity and insert
\* a fresh job, bound to the still-current old plan, without changing the old
\* row. Two symbolic request keys race for the same failed parent.
RetryJob(context, j, expected, key) ==
    LET r == jobs[j]
        child == IF key = 1 THEN RetryA ELSE RetryB
    IN /\ Online /\ (Fault = "retry-control" \/ Kind(j) \notin {"CONFIG", "CLEANUP"})
       /\ CanOperate(context.actor, j) /\ (Fault = "stale-retry" \/ InputsCurrent(j))
       /\ r.version = expected /\ r.state = "FAILED" /\ r.retryable
       /\ (Fault = "duplicate-retry" \/ Children(j) = {})
       /\ jobs[child].state = "ABSENT" /\ HasAdmission(child)
       /\ jobs' = [jobs EXCEPT ![child] = [Row(r.target, now, j, key) EXCEPT !.retryContext = context]]
       /\ admitted' = admitted \cup {child}
       /\ UNCHANGED <<now, process, generation, inputVersion, sourceAvailable,
                      dependencyUp, tombstone, held, interactive, issued, replayed, rejected>>

RetryReceipt(c) == [jobId |-> c, state |-> "QUEUED", version |-> 1]
RetryReply(context, j, expected, key) ==
    LET children == {c \in Children(j) : /\ jobs[c].retryKey = key
        /\ (jobs[c].retryContext.actor = context.actor \/ Fault = "retry-ignore-principal")
        /\ (jobs[c].retryContext.delegation = context.delegation \/ Fault = "retry-ignore-delegation")} IN
    IF Online /\ CanOperate(context.actor, j) /\ jobs[j].version = expected /\ children # {}
    THEN <<RetryReceipt(CHOOSE c \in children : TRUE)>> ELSE <<>>

\* Split bounded workloads: clocks are primary DB ticks, never worker times.
\* One dispatcher incarnation and one process restart; the crash drops its
\* local permits, not durable rows. Reclaim still waits for the old DB lease.
\* Worker IDs identify lease owners, not CPU threads or process-wide capacity.
Tick == now < MaxClock /\ now' = now + 1 /\ UNCHANGED <<process, jobs, admitted,
          generation, inputVersion, sourceAvailable, dependencyUp, tombstone,
          held, interactive, issued, replayed, rejected>>
Crash ==
    /\ process = "up" /\ Index \in admitted
    /\ process' = "down" /\ held' = {} /\ interactive' = FALSE
    /\ UNCHANGED <<now, jobs, admitted, generation, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, issued, replayed, rejected>>
Restart ==
    /\ process = "down" /\ process' = "restarted"
    /\ UNCHANGED <<now, jobs, admitted, generation, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, held, interactive, issued, replayed, rejected>>
AdvanceGeneration ==
    /\ generation = 1 /\ generation' = 2
    /\ UNCHANGED <<now, process, jobs, admitted, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, held, interactive, issued, replayed, rejected>>
AdvanceInput ==
    /\ inputVersion = 1 /\ inputVersion' = 2
    /\ UNCHANGED <<now, process, jobs, admitted, generation, sourceAvailable,
                   dependencyUp, tombstone, held, interactive, issued, replayed, rejected>>
RevokeSource ==
    /\ sourceAvailable /\ sourceAvailable' = FALSE
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion,
                   dependencyUp, tombstone, held, interactive, issued, replayed, rejected>>
LoseDependency ==
    /\ dependencyUp /\ dependencyUp' = FALSE
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion,
                   sourceAvailable, tombstone, held, interactive, issued, replayed, rejected>>

TakeInteractive ==
    /\ Online /\ ~interactive /\ interactive' = TRUE
    /\ (Fault # "shared-interactive" \/ ~\E j \in held : Pool(j) = "ordinary")
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, held, issued, replayed, rejected>>
\* Success, rejection, cancellation, timeout and local exception release the
\* same foreground reservation; this is independent of any durable enqueue.
ReleaseInteractive ==
    /\ interactive /\ interactive' = FALSE
    /\ UNCHANGED <<now, process, jobs, admitted, generation, inputVersion, sourceAvailable,
                   dependencyUp, tombstone, held, issued, replayed, rejected>>

RunJobs == CASE Scenario = "pools" -> {Index, Import, Bulk, Purge}
              [] Scenario = "retry" -> {Index} \cup Successors
              [] Scenario = "reads" -> {}
              [] Scenario = "import-read" -> {Import}
              [] OTHER -> {Index}
Next ==
    \/ \E j \in RunJobs \ Successors : Submit(j)
    \/ \E j \in RunJobs :
        \/ \E w \in (IF Scenario = "lease" THEN Workers ELSE {"worker-a"}) : Claim(j, w)
        \/ /\ (Scenario # "pools" \/ j \in {Bulk, Purge})
           /\ \E expected \in Versions(j) : CancelJob(Owner(j), j, expected)
        \/ ExpireLease(j) \/ ExpireBudget(j)
    \/ \E s \in issued :
        LET j == s.job IN
        \/ CommitResult(j, s)
        \/ /\ Scenario # "pools" /\ (ReplayResult(j, s) \/ RejectResult(j, s))
        \/ /\ (Scenario # "pools" \/ j \in {Bulk, Purge})
           /\ \E reason \in {"transient", "permanent"} : WorkerFailure(j, s, reason)
        \/ /\ Scenario = "lease"
           /\ (Renew(j, s) \/ \E w \in Workers : ReclaimShard(j, s, w))
        \/ /\ j = Bulk /\ \E state \in Parked : ParkConfig(s, state)
    \/ /\ Scenario \in {"retry", "pools"}
       /\ \E j \in (IF Scenario = "retry" THEN {Index} ELSE {Bulk, Purge}) :
            \E expected \in Versions(j), key \in {1, 2} :
                RetryJob(RetryContext(Owner(j), "direct"), j, expected, key)
    \/ /\ Scenario \in {"lease", "restart", "retry", "inputs"} /\ Tick
    \/ /\ Scenario = "restart" /\ (Crash \/ Restart)
    \/ /\ Scenario \in {"inputs", "retry"} /\ (AdvanceGeneration \/ AdvanceInput)
    \/ /\ Scenario \in {"inputs", "reads", "import-read"} /\ RevokeSource
    \/ /\ Scenario = "inputs" /\ LoseDependency
    \/ /\ Scenario \in {"pools", "restart"} /\ (TakeInteractive \/ ReleaseInteractive)

Spec == Init /\ [][Next]_vars
\* No fairness assumption or eventual completion claim. A dependency can stay
\* unavailable, and a bounded clock or an idle dispatcher can stop progressing.
\* Production progress needs DB clock/transactions, dependency recovery, reap
\* and dispatch fairness (including rotation across KBs/types), enough independent
\* worker/DB/queue/model capacity, bounded attempts, and trusted cleanup/repair.

\* JobService.GetJob and ListJobs are pure read snapshots at their release point.
\* The List result is the authorized ordered stream before transport pagination;
\* cursor signing, expiry and identity binding are not repeated in this model.
Visible(actor, j) ==
    /\ Online /\ j \in admitted
    /\ IF j = Purge THEN actor = "alice"
       ELSE /\ actor = Owner(j) \/ Manages(actor, KB(j))
            /\ SourceCurrent(j) \/ (Fault = "import-read-stale" /\ j = Import /\ jobs[j].state = "SUCCEEDED")
Progress(j) == [jobId |-> j, state |-> jobs[j].state,
                version |-> jobs[j].version, attempts |-> jobs[j].attempts]
JobView(j) ==
    IF j = Purge THEN Progress(j)
    ELSE LET r == jobs[j]
             draft == IF Fault = "import-generation" THEN NoDraftRef ELSE r.draftRef
             built == r.state = "SUCCEEDED" /\ (Root(j) = Index \/ (j = Import /\ Fault = "import-generation"))
         IN [jobId |-> j, state |-> r.state, version |-> r.version,
             attempts |-> r.attempts, kind |-> Kind(j), kbId |-> KB(j),
             documentId |-> draft.documentId, revision |-> draft.revision,
             generationId |-> IF built THEN r.result.target.generation ELSE 0,
             createdAt |-> r.created, failure |-> r.failure]
GetJob(actor, j) == IF Visible(actor, j) THEN <<JobView(j)>> ELSE <<>>
Before(a, b) == jobs[a].created > jobs[b].created \/ (jobs[a].created = jobs[b].created /\ a < b)
RECURSIVE Ordered(_)
Ordered(ids) ==
    IF ids = {} THEN <<>>
    ELSE LET first == CHOOSE j \in ids : \A other \in ids \ {j} : Before(j, other)
         IN <<JobView(first)>> \o Ordered(ids \ {first})
ListJobs(actor, kb, state, includeManaged) ==
    IF ~Online \/ (includeManaged /\ ~Manages(actor, kb)) THEN [allowed |-> FALSE, rows |-> <<>>]
    ELSE [allowed |-> TRUE, rows |-> Ordered({j \in JobIds :
        /\ (kb = "" \/ KB(j) = kb) /\ (state = "" \/ jobs[j].state = state)
        /\ IF Fault = "unscoped-reads" /\ includeManaged /\ j = Index THEN j \in admitted
           ELSE Visible(actor, j) /\ (includeManaged \/ actor = Owner(j))})]

TypeOK ==
    /\ now \in 0..MaxClock /\ process \in Processes /\ DOMAIN jobs = JobIds
    /\ admitted \subseteq JobIds /\ held \subseteq JobIds /\ interactive \in BOOLEAN
    /\ generation \in 1..2 /\ inputVersion \in 1..2
    /\ sourceAvailable \in BOOLEAN /\ dependencyUp \in BOOLEAN /\ tombstone \in BOOLEAN
    /\ replayed \subseteq JobIds /\ rejected \subseteq JobIds
    /\ \A j \in JobIds :
        /\ jobs[j].state \in States /\ jobs[j].version \in Nat
        /\ jobs[j].fence \in Nat /\ jobs[j].shardFence \in Nat
        /\ jobs[j].attempts \in 0..MaxAttempts /\ jobs[j].completed \in 0..1
        /\ jobs[j].failure \in FailureCodes /\ jobs[j].retryable \in BOOLEAN
        /\ jobs[j].target \in [generation : 1..2, inputVersion : 1..2]

DurableEnqueue == admitted = {j \in JobIds : jobs[j].state # "ABSENT"}
PermitOwnership ==
    /\ Cardinality(OrdinaryOutstanding) <= OrdinaryCapacity
    /\ \A lane \in Lanes : Cardinality({j \in held : Pool(j) = lane}) <= 1
    /\ held = {j \in JobIds : Online /\ jobs[j].state = "RUNNING"
                             /\ jobs[j].lease.process = process}
    /\ ~Online => ~interactive
InteractiveIsolation == Online /\ ~interactive => ENABLED TakeInteractive
OrdinaryBackpressure ==
    Cardinality(OrdinaryOutstanding) = OrdinaryCapacity =>
    \A j \in Roots : Pool(j) = "ordinary" => ~ENABLED Submit(j)
CleanupStaysDeleted == Purge \in admitted => tombstone

RetryIsSingle == \A j \in JobIds : Cardinality(Children(j)) <= 1
RetryReceiptsArePrivate == \A c \in Children(Index), context \in RetryContexts :
    LET reply == RetryReply(context, Index, jobs[Index].version, jobs[c].retryKey) IN
    IF Online /\ CanOperate(context.actor, Index) /\ context = jobs[c].retryContext
    THEN reply = <<RetryReceipt(c)>> ELSE reply = <<>>
RetryKeepsFailedParent ==
    \A j \in JobIds : Children(j) # {} =>
        /\ jobs[j].state = "FAILED" /\ jobs[j].retryable /\ Kind(j) \notin {"CONFIG", "CLEANUP"}
        /\ \A c \in Children(j) : jobs[c].target = jobs[j].target /\ c # j
CancelVersionBound ==
    \A j \in JobIds : jobs[j].state = "CANCELLED" =>
        /\ j # Purge /\ jobs[j].cancel # EmptyCancel
        /\ jobs[j].cancel.expected + 1 = jobs[j].version /\ jobs[j].result = EmptyResult
ResultOnce ==
    \A j \in JobIds :
        IF jobs[j].state = "SUCCEEDED"
        THEN /\ jobs[j].completed = 1 /\ jobs[j].result \in issued /\ jobs[j].result.job = j
             /\ jobs[j].draftRef = (IF j = Import THEN ImportedDraft ELSE NoDraftRef)
        ELSE /\ jobs[j].completed = 0 /\ jobs[j].result = EmptyResult /\ jobs[j].draftRef = NoDraftRef

CommitUsesAuthority == [] [\A j \in JobIds : jobs'[j].completed > jobs[j].completed =>
    LET r == jobs[j]
        s == jobs'[j].result
    IN /\ r.state = "RUNNING" /\ j \in held
       /\ s.process = process /\ r.lease.process = process /\ r.shard.process = process
       /\ s.jobWorker = r.lease.worker /\ s.jobFence = r.fence
       /\ s.shardWorker = r.shard.worker /\ s.shardFence = r.shardFence
       /\ now < r.lease.until /\ now < r.shard.until /\ now < r.deadline
       /\ s.target = r.target /\ s.target = Target(j)
       /\ (Root(j) = RestrictedInput => sourceAvailable)
       /\ (Root(j) = Index => dependencyUp)]_vars

RetryUsesAuthority == [] [\A c \in Successors : c \notin admitted /\ c \in admitted' =>
    LET j == jobs'[c].parent IN
    /\ jobs[j].state = "FAILED" /\ jobs[j].retryable
    /\ jobs'[c].target = jobs[j].target /\ jobs'[c].target = Target(j) /\ SourceCurrent(j)
    /\ jobs'[c].state = "QUEUED" /\ jobs'[c].attempts = 0 /\ c \notin held']_vars

TerminalRowsFrozen == [] [\A j \in JobIds : jobs[j].state \in Terminal => jobs'[j] = jobs[j]]_vars
CrashPreservesJobs == [] [(process' # process) =>
    UNCHANGED <<jobs, admitted, issued, tombstone>>]_vars

\* Independent scope oracle for the durable read fixture: management of A
\* cannot see B, memory, or cleanup; losing source authorization hides Index.
Ids(rows) == [i \in 1..Len(rows) |-> rows[i].jobId]
ScopedReads ==
    /\ GetJob("admin", Import) = <<>> /\ GetJob("admin", Memory) = <<>>
    /\ GetJob("admin", Purge) = <<>>
    /\ DOMAIN GetJob("alice", Purge)[1] = {"jobId", "state", "version", "attempts"}
    /\ Ids(GetJob("alice", Index)) = (IF sourceAvailable THEN <<Index>> ELSE <<>>)
    /\ Ids(GetJob("admin", Index)) = (IF sourceAvailable THEN <<Index>> ELSE <<>>)
    /\ Ids(ListJobs("admin", "A", "", TRUE).rows) = (IF sourceAvailable THEN <<Index, Bulk>> ELSE <<Bulk>>)
    /\ Ids(ListJobs("alice", "", "", FALSE).rows) = (IF sourceAvailable THEN <<Index, Purge, Memory>> ELSE <<Purge, Memory>>)
    /\ Ids(ListJobs("bob", "", "FAILED", FALSE).rows) = <<Import, Bulk>>
    /\ Ids(ListJobs("bob", "", "RUNNING", FALSE).rows) = <<>>
    /\ ~ListJobs("admin", "", "", TRUE).allowed
    /\ ~ListJobs("admin", "B", "", TRUE).allowed

\* NoDraftRef and generation 0 represent absent wire fields.
ImportReadContract ==
    LET detail == GetJob("bob", Import)
        listed == ListJobs("bob", "B", "", FALSE).rows
    IN /\ GetJob("admin", Import) = <<>>
       /\ GetJob("b-admin", Import) = detail /\ ListJobs("b-admin", "B", "", TRUE).rows = detail
       /\ IF ~Online \/ Import \notin admitted \/ ~sourceAvailable
          THEN detail = <<>> /\ listed = <<>>
          ELSE /\ Len(detail) = 1 /\ listed = detail
               /\ detail[1].state = jobs[Import].state /\ detail[1].version = jobs[Import].version
               /\ detail[1].generationId = 0
               /\ IF jobs[Import].state = "SUCCEEDED"
                  THEN detail[1].documentId = "imported-document" /\ detail[1].revision = 1
                  ELSE detail[1].documentId = "" /\ detail[1].revision = 0

NoImportedDraftRead == [](~(jobs[Import].state = "SUCCEEDED" /\ sourceAvailable /\
                            GetJob("bob", Import)[1].documentId = "imported-document" /\
                            ListJobs("bob", "B", "SUCCEEDED", FALSE).rows = GetJob("bob", Import)))
NoImportedJobHiddenAfterRevocation == [](~(jobs[Import].state = "SUCCEEDED" /\ ~sourceAvailable /\
    GetJob("bob", Import) = <<>> /\ ListJobs("bob", "B", "SUCCEEDED", FALSE).rows = <<>>))

\* A reach case checks the negation, so a counterexample is the intended path.
NoCurrentReplay == [] (~(Index \in replayed /\ jobs[Index].state = "SUCCEEDED"
                         /\ GetJob("alice", Index)[1].state = "SUCCEEDED"))
NoReclaimedWin == [] (~(jobs[Index].state = "SUCCEEDED" /\ jobs[Index].attempts = 2
    /\ Index \in rejected /\ now >= LeaseSpan
    /\ \E s \in issued : s.jobFence = 1 /\ s.jobWorker # jobs[Index].result.jobWorker))
NoRenewal == [] (~(jobs[Index].state = "RUNNING" /\ jobs[Index].attempts = 1
                   /\ jobs[Index].lease.until > jobs[Index].created + LeaseSpan
                   /\ now = 1 /\ jobs[Index].created = 0 /\ jobs[Index].shard.until = 3))
NoRetrySuccessor == [] (~(jobs[Index].attempts = MaxAttempts
    /\ jobs[Index].state = "FAILED" /\ \E c \in Children(Index) :
       jobs[c].state = "SUCCEEDED" /\ RetryReply(RetryContext("alice", "direct"), Index,
                                                 jobs[Index].version, jobs[c].retryKey) = <<RetryReceipt(c)>>))
NoOtherRetryCallerRejected == [](~(\E c \in Children(Index) :
    LET key == jobs[c].retryKey
        version == jobs[Index].version
        admin == RetryContext("admin", "direct")
    IN /\ CanOperate(admin.actor, Index) /\ Cardinality(Children(Index)) = 1
       /\ RetryReply(RetryContext("alice", "direct"), Index, version, key) = <<RetryReceipt(c)>>
       /\ RetryReply(admin, Index, version, key) = <<>>
       /\ RetryReply(RetryContext("alice", "delegated"), Index, version, key) = <<>>
       /\ ~ENABLED RetryJob(admin, Index, version, 3 - key)))
NoCancelWin == [] (~(jobs[Index].state = "CANCELLED" /\ jobs[Index].attempts = 1 /\ Index \in rejected))
NoDeadlineFailure == [] (~(jobs[Index].state = "FAILED" /\ jobs[Index].failure = "deadline"
                           /\ jobs[Index].attempts = 1 /\ Index \notin held))
NoIsolatedProgress == [] (~(Index \in held /\ jobs[Import].state = "QUEUED"
                           /\ Bulk \in held /\ interactive /\ jobs[Purge].state = "SUCCEEDED"))
NoCleanupFailure == [] (~(tombstone /\ jobs[Purge].state = "FAILED" /\ Purge \notin held))
NoRestartedWork == [] (~(jobs[Index].state = "SUCCEEDED" /\ jobs[Index].attempts = 1
                         /\ jobs[Index].result.process = "restarted"))
NoDependencyBlock == [] (~(jobs[Index].state = "RUNNING" /\ ~dependencyUp /\ Index \in rejected))
NoFilteredRead == [] (~(~sourceAvailable /\ GetJob("alice", Index) = <<>>
                       /\ Ids(ListJobs("admin", "A", "", TRUE).rows) = <<Bulk>>))
=============================================================================
