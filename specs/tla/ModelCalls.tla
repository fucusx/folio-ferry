---------------------------- MODULE ModelCalls ----------------------------
EXTENDS Integers, FiniteSets, Sequences

CONSTANTS Scenario, Kind, Remote, Agreement, MaxAttempts, FeeCap, Fault
P == INSTANCE ReadPaging

(* One immutable profile ID and one logical operation per instance. An
   attempt's identity is (logical ID, sequence number), never provider data.
   Time is trusted, discrete and nondecreasing. Liveness is not asserted. *)
ProfileId == "approved@1"
LogicalId == "job7:batch3"
Use == CASE Kind = "dense" -> "encode-query" [] Kind = "sparse" -> "encode-document"
         [] Kind = "rerank" -> "rerank-query" [] OTHER -> "compile-wiki"
Units == <<"A","B">>
Sources == {"source-A", "source-B"}
ApprovedEndpoint == IF Remote THEN "svc:approved-remote" ELSE "svc:approved-local"
ProfileInput(endpoint) ==
    [id |-> ProfileId, kind |-> Kind, uses |-> {Use}, endpoint |-> endpoint,
     secretRef |-> "synthetic-credential-reference",
     revision |-> "fixed-r1", template |-> "fixed-input-v1", tokenizer |-> "tokens-v1",
     locality |-> IF Remote THEN "remote" ELSE "local",
     dimensions |-> CASE Kind = "dense" -> 2 [] Kind = "sparse" -> 8 [] OTHER -> 0,
     maxInput |-> 6, maxOutput |-> IF Kind = "generate" THEN 2 ELSE 0,
     maxBatch |-> 2, contextLimit |-> 10, timeout |-> 2,
     retries |-> MaxAttempts-1, concurrent |-> 1, requestsPerWindow |-> MaxAttempts]
Charge == 8
Stamp == 0
NoProfile == [present |-> FALSE]
NoProbe == [present |-> FALSE]
NoReply == [present |-> FALSE]
NoConsumed == [present |-> FALSE]

VARIABLES registration, epoch, enabled, probe, ping, enabledBy, env, now,
          attempts, delivery, consumed
vars == <<registration,epoch,enabled,probe,ping,enabledBy,env,now,attempts,delivery,consumed>>

Init ==
    /\ registration = NoProfile /\ epoch = 0 /\ enabled = FALSE
    /\ probe = NoProbe /\ ping = NoProbe /\ enabledBy = NoProbe
    /\ env = [route |-> ApprovedEndpoint, external |-> FALSE, hardExternal |-> TRUE,
               block |-> FALSE, grantsKnown |-> TRUE, owned |-> TRUE, authority |-> 1,
               live |-> Sources, read |-> Sources, send |-> Sources, cfg |-> 1,
               fence |-> 1, target |-> 1, actualManifest |-> Sources,
               feeKnown |-> TRUE, feeLimit |-> FeeCap, bindable |-> {"kb-a"}, bindingEpoch |-> 1]
    /\ now = Stamp /\ attempts = <<>> /\ delivery = NoReply /\ consumed = NoConsumed

ModelAdmin(actor) == actor = "admin"
Libraries == {"kb-a", "kb-b"}
(* Trusted host adapter resolves the real library and grants. Management of
   the library is not model administration or permission to dispatch. *)
KbManage(actor, library) ==
    (actor = "kb-manager" /\ library = "kb-a") \/ (actor = "shared-manager" /\ library \in Libraries)
Registered == registration.present
Profile == registration.profile
EndpointApproved(endpoint) == endpoint = ApprovedEndpoint /\ endpoint = env.route
ProbeCurrent(result) ==
    result.present /\ result.passed /\ result.revision = Profile.revision
    /\ result.endpoint = Profile.endpoint /\ EndpointApproved(result.endpoint)
    /\ now < result.checked + 2
GoodProbeForEnable == ProbeCurrent(probe) /\ probe.epoch = epoch
ProbeAfterEnable == probe.present /\ probe.passed /\ probe.revision = Profile.revision
    /\ probe.endpoint = Profile.endpoint
    /\ (probe.epoch = epoch \/ probe = enabledBy)

RegisterModel(actor, expected, input) ==
    /\ ModelAdmin(actor) /\ expected = 0 /\ ~Registered /\ input = ProfileInput(ApprovedEndpoint)
    /\ EndpointApproved(input.endpoint)
    /\ registration' = [present |-> TRUE, profile |-> input]
    /\ epoch' = 1 /\ enabled' = FALSE
    /\ UNCHANGED <<probe,ping,enabledBy,env,now,attempts,delivery,consumed>>

(* Split synthetic probe start/completion across an epoch/route change. No
   application input can be supplied to this control-plane call. *)
StartProbeModel(actor, expected) ==
    /\ ModelAdmin(actor) /\ Registered /\ expected = epoch /\ ~ping.present
    /\ Scenario = "lifecycle" \/ (~enabled /\ ~GoodProbeForEnable)
    /\ EndpointApproved(Profile.endpoint)
    /\ ping' = [present |-> TRUE, epoch |-> epoch, endpoint |-> Profile.endpoint,
                revision |-> Profile.revision, payload |-> "synthetic-fixture"]
    /\ UNCHANGED <<registration,epoch,enabled,probe,enabledBy,env,now,attempts,delivery,consumed>>
FinishProbeModel(passed) ==
    /\ ping.present /\ ping' = NoProbe
    /\ probe' = IF ping.epoch = epoch /\ EndpointApproved(ping.endpoint) THEN
                   [present |-> TRUE, epoch |-> ping.epoch, endpoint |-> ping.endpoint,
                    revision |-> ping.revision, passed |-> passed, checked |-> now]
                ELSE probe
    /\ UNCHANGED <<registration,epoch,enabled,enabledBy,env,now,attempts,delivery,consumed>>
SetModelEnabled(actor, expected, desired) ==
    /\ ModelAdmin(actor) /\ Registered /\ expected = epoch /\ epoch < 4 /\ desired # enabled
    /\ ~desired \/ (IF Fault = "enable-without-probe" THEN TRUE ELSE GoodProbeForEnable)
    /\ epoch' = epoch+1 /\ enabled' = desired
    /\ enabledBy' = IF desired THEN probe ELSE NoProbe
    /\ UNCHANGED <<registration,probe,ping,env,now,attempts,delivery,consumed>>

(* One immutable profile ID; ID ordering is trivial. The host supplies
   its current allowlist for this profile keyed by the actual library.
   Results show binding eligibility, not a promise that any inputs may be
   sent: dispatch still checks current route, inputs, policy and budgets.
   Fixed row cost abstracts encoded size after envelope/cursor reserve. *)
Denied == [status |-> "DENIED"]
NoCursor == [present |-> FALSE]
ModelPage(rows, binding, limit, budget, cursor) ==
    IF limit \notin 0..100 THEN [status |-> "BAD_FIELD"]
    ELSE IF cursor.present /\ ~P!PageCursorValid(cursor.value,binding,now)
         THEN [status |-> "CURSOR_STALE"]
    ELSE LET after == IF cursor.present THEN cursor.value.after ELSE 0
             page == P!PageSlice(rows, [i \in 1..Len(rows) |-> 1], after,
                                IF limit = 0 THEN 20 ELSE limit, budget)
         IN IF page.oversized THEN [status |-> "SIZE_LIMIT"]
            ELSE [status |-> "OK", items |-> page.items,
                  cursor |-> IF page.more THEN
                     [present |-> TRUE, value |-> P!PageCursor(binding,page.nextAfter,
                                          IF cursor.present THEN cursor.value.expiresAt ELSE now+1)]
                     ELSE NoCursor]
Record == [profile |-> Profile, enabled |-> enabled, version |-> epoch, lastProbe |-> probe]
GetModel(actor, id) == IF ModelAdmin(actor) /\ Registered /\ id = ProfileId THEN {Record} ELSE {}
MatchesKind(kind) == kind = "" \/ kind = Profile.kind
ListModels(actor, kind, state, limit, budget, cursor) ==
    IF ModelAdmin(actor) \/ (Fault = "list-models-kb-manage" /\ Registered /\ KbManage(actor,"kb-a")) THEN
      LET rows == IF Registered /\ MatchesKind(kind) /\
                       (Fault = "list-models-ignore-enabled" \/ enabled \in state)
                  THEN <<Record>> ELSE <<>>
      IN ModelPage(rows, <<"admin",actor,"direct",kind,state,epoch,probe>>, limit,budget,cursor)
    ELSE Denied
Usable == [id |-> Profile.id, kind |-> Profile.kind, locality |-> Profile.locality,
           dimensions |-> Profile.dimensions, tokenizer |-> Profile.tokenizer,
           maxInput |-> Profile.maxInput, maxOutput |-> Profile.maxOutput, maxBatch |-> Profile.maxBatch]
UsableView == IF Fault = "usable-internal-profile" THEN Profile ELSE Usable
HostAllows(library) == CASE Fault = "usable-cross-library" -> env.bindable # {}
                        [] Fault = "usable-stale-allowlist" -> library \in {"kb-a","kb-b"}
                                               /\ (library = "kb-a" \/ env.bindingEpoch > 1)
                        [] OTHER -> library \in env.bindable
ListUsableModels(actor, library, kind, limit, budget, cursor) ==
    IF KbManage(actor, library) THEN
      LET rows == IF Registered /\ enabled /\ MatchesKind(kind) /\ HostAllows(library) THEN <<UsableView>> ELSE <<>>
      IN ModelPage(rows, <<"usable",actor,"direct",library,kind,epoch,env.bindingEpoch>>, limit,budget,cursor)
    ELSE Denied

(* Prepared input is independently checked against trusted request/manifest,
   catalog, execution, and policy records. Upper deadline is the minimum of
   request, job, proof and stage. Dispatch additionally clamps model timeout.
   Two tokenized input items use six tokens total including the wrappers. *)
Min(a,b) == IF a < b THEN a ELSE b
UpperDeadline == Min(Min(4,5),Min(4,5))
Context(use, manifest) ==
    [id |-> LogicalId, use |-> use, manifest |-> manifest, units |-> Units,
     profile |-> ProfileId, epoch |-> epoch, revision |-> Profile.revision,
     endpoint |-> Profile.endpoint, template |-> Profile.template,
     mode |-> IF use = "encode-query" \/ use = "rerank-query" THEN "query" ELSE "build",
     cfg |-> env.cfg, fence |-> env.fence, target |-> env.target,
     authority |-> env.authority, input |-> <<3,3>>, maxOutput |-> Profile.maxOutput]

ModelCurrent(c) ==
    /\ Registered /\ enabled /\ ProbeAfterEnable /\ c.profile = Profile.id /\ c.epoch = epoch
    /\ c.revision = Profile.revision /\ c.template = Profile.template /\ c.use \in Profile.uses
RouteAllowed(c) ==
    /\ c.endpoint = Profile.endpoint /\ EndpointApproved(c.endpoint)
    /\ ~Remote \/ (env.external /\ env.hardExternal)
AuthorizationCurrent(c) ==
    /\ env.grantsKnown /\ env.owned /\ c.authority = env.authority
    /\ c.manifest = env.actualManifest /\ c.manifest = Sources
    /\ c.manifest \subseteq env.live /\ c.manifest \subseteq env.read /\ c.manifest \subseteq env.send
(* A query uses the active binding. Build-only context also needs a live
   desired-generation lease; env.cfg is the mode-appropriate version. *)
ExecutionCurrent(c) == c.cfg = env.cfg /\ c.target = env.target
                      /\ (c.mode = "build" => c.fence = env.fence)
Current(c) == ModelCurrent(c) /\ RouteAllowed(c) /\ AuthorizationCurrent(c)
            /\ ExecutionCurrent(c) /\ now < UpperDeadline /\ ~env.block
InputQtyOK(c) == /\ Len(c.input) = Len(c.units) /\ Len(c.units) <= Profile.maxBatch
                /\ \A i \in 1..Len(c.input) : c.input[i] <= Profile.maxInput
                /\ c.maxOutput <= Profile.maxOutput
                /\ c.input[1] + c.input[2] + c.maxOutput <= Profile.contextLimit
FeeFor(c) == c.input[1]+c.input[2]+c.maxOutput
RECURSIVE Booked(_)
Booked(xs) == IF Len(xs) = 0 THEN 0 ELSE Head(xs).fee + Booked(Tail(xs))
Slots == Cardinality({i \in 1..Len(attempts) : attempts[i].state \in {"QUEUED","SENT"}})
BudgetOK(c) == /\ env.feeKnown /\ InputQtyOK(c) /\ Slots < Profile.concurrent
               /\ Len(attempts) < Profile.requestsPerWindow
               /\ Booked(attempts) + FeeFor(c) <= env.feeLimit

RetryFrom(a) == a.state = "TEMPORARY" \/ a.state = "NOT_RUN"
    \/ (a.state = "UNKNOWN" /\ Agreement)
RetryAllowed == IF Len(attempts) = 0 THEN TRUE ELSE
    LET a == attempts[Len(attempts)] IN
        /\ now > a.finished /\ Len(attempts) <= Profile.retries
        /\ a.ctx.cfg = env.cfg /\ a.ctx.fence = env.fence /\ a.ctx.target = env.target
        /\ a.ctx.epoch = epoch /\ a.ctx.authority = env.authority
        /\ RetryFrom(a)
Attempt(c) == [number |-> Len(attempts)+1, ctx |-> c, state |-> "QUEUED", fee |-> FeeFor(c),
                deadline |-> 0, finished |-> -1, mapped |-> <<>>]
Reserve(use, manifest) ==
    /\ Len(attempts) < MaxAttempts /\ Registered
    /\ IF Fault = "retry-unknown" /\ Len(attempts) > 0 THEN
          RetryAllowed \/ (attempts[Len(attempts)].state = "UNKNOWN" /\ now > attempts[Len(attempts)].finished)
       ELSE RetryAllowed
    /\ LET c == Context(use,manifest) IN
         /\ Current(c) /\ InputQtyOK(c)
         /\ Fault = "skip-budget" \/ BudgetOK(c)
         /\ attempts' = Append(attempts,Attempt(c))
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,delivery,consumed>>

Dispatch(i) ==
    LET a == attempts[i] IN
      /\ a.state = "QUEUED"
      /\ IF Fault = "dispatch-stale-grants" THEN
            ModelCurrent(a.ctx) /\ RouteAllowed(a.ctx) /\ ExecutionCurrent(a.ctx)
            /\ now < UpperDeadline /\ ~env.block
         ELSE Current(a.ctx)
      /\ env.feeKnown /\ Booked(attempts) <= env.feeLimit
      /\ attempts' = [attempts EXCEPT ![i].state = "SENT",
                                       ![i].deadline = Min(UpperDeadline, now+Profile.timeout)]
      /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,delivery,consumed>>

DropQueued(i) ==
    /\ attempts[i].state = "QUEUED"
    /\ (~Current(attempts[i].ctx) \/ ~env.feeKnown \/ Booked(attempts) > env.feeLimit)
    /\ attempts' = [attempts EXCEPT ![i].state = "INVALID", ![i].fee = 0, ![i].finished = now]
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,delivery,consumed>>

(* Receipt correlation comes from trusted adapter handle i. The payload can
   be reordered by explicit IDs; missing/duplicate IDs cannot be repaired by
   another batch. Scalar/vector/structure checks are supplied by validators.
   The generator fixture abstracts validated output linked to the two inputs;
   the atom, not this batch map, checks its branch and individual citations. *)
ResultFor(unit) == [unit |-> unit, value |-> IF unit = "A" THEN 3 ELSE 5]
Truth == <<ResultFor("A"), ResultFor("B")>>
BadNumericOrStructure == CASE Kind = "dense" -> {"wrong-dimensions", "non-finite", "zero-norm"}
                   [] Kind = "sparse" -> {"bad-coordinate", "non-finite", "duplicate-coordinate", "all-zero"}
                   [] Kind = "rerank" -> {"non-finite"}
                   [] OTHER -> {"bad-structure", "false-evidence", "truncated"}
Reply(i, form) ==
    [present |-> TRUE, attempt |-> i, logical |-> LogicalId,
     valid |-> form \notin BadNumericOrStructure,
     revision |-> IF form = "wrong-model" THEN "old-r0" ELSE Profile.revision,
     template |-> IF form = "wrong-template" THEN "old-template" ELSE Profile.template,
     items |-> CASE form = "missing" -> <<ResultFor("B")>>
                  [] form = "duplicate" -> <<ResultFor("B"),ResultFor("B")>>
                  [] form = "ordered" \/ Kind = "generate" -> Truth
                  [] OTHER -> <<ResultFor("B"),ResultFor("A")>>]
Forms == IF Scenario = "shape" THEN
           {"reordered", "ordered", "missing", "duplicate", "wrong-model", "wrong-template"}
             \cup BadNumericOrStructure ELSE {"reordered"}
PayloadMatches(a,r) ==
    /\ r.revision = a.ctx.revision /\ r.template = a.ctx.template
    /\ Len(r.items) = Len(a.ctx.units)
    /\ {r.items[k].unit : k \in 1..Len(r.items)} = {a.ctx.units[k] : k \in 1..Len(a.ctx.units)}
MapToRequest(a,r) == [k \in 1..Len(a.ctx.units) |->
    CHOOSE item \in {r.items[j] : j \in 1..Len(r.items)} : item.unit = a.ctx.units[k]]
Receive(i,form) ==
    /\ ~delivery.present /\ attempts[i].state \in {"SENT","UNKNOWN"}
    /\ delivery' = Reply(i,form)
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,attempts,consumed>>
SameAttempt(a,r) == r.attempt = a.number /\ r.logical = a.ctx.id
ReadyToConsume(a,r) == a.state = "SENT" /\ now < a.deadline /\ Current(a.ctx)
                       /\ PayloadMatches(a,r)
Consumable(a,r) == ReadyToConsume(a,r) /\ SameAttempt(a,r) /\ r.valid
Consume(i) ==
    LET a == attempts[i] IN
      /\ delivery.present /\ ~consumed.present
      /\ IF Fault = "consume-stale-model" THEN
            a.state = "SENT" /\ enabled /\ RouteAllowed(a.ctx) /\ AuthorizationCurrent(a.ctx)
            /\ ExecutionCurrent(a.ctx) /\ now < a.deadline /\ ~env.block
            /\ PayloadMatches(a,delivery) /\ SameAttempt(a,delivery) /\ delivery.valid
         ELSE /\ ReadyToConsume(a,delivery)
              /\ (Fault = "consume-wrong-attempt" \/ SameAttempt(a,delivery))
              /\ (Fault = "skip-result-validation" \/ delivery.valid)
      /\ LET mapped == IF Fault = "positional-result" THEN delivery.items ELSE MapToRequest(a, delivery)
         IN /\ attempts' = [attempts EXCEPT ![i].state = "CONSUMED", ![i].mapped = mapped,
                                           ![i].fee = FeeFor(a.ctx)-1, ![i].finished = now]
            /\ consumed' = [present |-> TRUE, attempt |-> i, mapped |-> mapped]
      /\ delivery' = NoReply
      /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now>>

DiscardResponse ==
    /\ delivery.present
    /\ LET i == delivery.attempt  a == attempts[delivery.attempt] IN
         /\ ~Consumable(a, delivery)
         /\ attempts' = IF a.state = "SENT" THEN
                           [attempts EXCEPT ![i].state = "INVALID", ![i].finished = now]
                        ELSE attempts
    /\ delivery' = NoReply
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,consumed>>

(* An unknown result frees a concurrency slot, not its reservation. Trusted
   billing may confirm no execution, or a known charge without a result. *)
TransportOutcome(i,state) ==
    /\ attempts[i].state = "SENT"
    /\ state # "UNKNOWN" \/ now >= attempts[i].deadline
    /\ IF delivery.present THEN delivery.attempt # i ELSE TRUE
    /\ attempts' = [attempts EXCEPT ![i].state = state,
                        ![i].fee = IF state = "TEMPORARY" THEN 1 ELSE @,
                        ![i].finished = now]
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,delivery,consumed>>
Reconcile(i, state) ==
    /\ attempts[i].state = "UNKNOWN"
    /\ attempts' = [attempts EXCEPT ![i].state = state,
                     ![i].fee = IF state = "NOT_RUN" THEN 0 ELSE FeeFor(attempts[i].ctx)-1]
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,now,delivery,consumed>>

ChangeEnvironment ==
    /\ \/ /\ Scenario = "auth"
          /\ \/ env' = [env EXCEPT !.external = TRUE]
             \/ Len(attempts) > 0 /\ (
                 \/ env' = [env EXCEPT !.block = TRUE]
                 \/ env' = [env EXCEPT !.hardExternal = FALSE]
                 \/ env' = [env EXCEPT !.live = {"source-A"}]
                 \/ env' = [env EXCEPT !.read = {"source-A"}]
                 \/ env' = [env EXCEPT !.send = {"source-A"}]
                 \/ env' = [env EXCEPT !.grantsKnown = FALSE]
                 \/ env' = [env EXCEPT !.owned = FALSE, !.authority = 2]
                 \/ env' = [env EXCEPT !.cfg = 2]
                 \/ env' = [env EXCEPT !.fence = 2]
                 \/ env' = [env EXCEPT !.target = 2]
                 \/ env' = [env EXCEPT !.route = "svc:unapproved"])
       \/ /\ Scenario = "budget"
          /\ \/ env' = [env EXCEPT !.feeLimit = 7]
             \/ env' = [env EXCEPT !.feeKnown = FALSE]
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,now,attempts,delivery,consumed>>
(* Model each independent invalidation in one scope rather than their
   powerset; they all compare against the same immutable attempt context. *)
AuthBaseline == [env EXCEPT !.external = TRUE, !.block = FALSE, !.hardExternal = TRUE,
                   !.live = Sources, !.read = Sources, !.send = Sources, !.grantsKnown = TRUE,
                   !.owned = TRUE, !.authority = 1, !.cfg = 1, !.fence = 1, !.target = 1,
                   !.route = ApprovedEndpoint]
EnvironmentNext == /\ (Scenario # "auth" \/ (now = 0 /\ (env = AuthBaseline \/ ~env.external)))
                   /\ ChangeEnvironment
BindingNext ==
    /\ Scenario = "reads" /\ enabled /\ env.bindingEpoch < 3
    /\ env' = [env EXCEPT !.bindable = IF env.bindingEpoch = 1 THEN Libraries ELSE {"kb-b"},
                          !.bindingEpoch = @+1]
    /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,now,attempts,delivery,consumed>>
Tick == /\ now < (IF Scenario = "retry" THEN 4 ELSE IF Scenario \in {"auth","lifecycle"} THEN 2 ELSE 0)
        /\ Scenario # "auth" \/ (Len(attempts) > 0 /\ env = AuthBaseline)
        /\ Scenario # "retry" \/ Len(attempts) > 0
        /\ Scenario # "lifecycle" \/ (~enabled /\ Len(attempts) = 0)
        /\ now' = now+1
        /\ UNCHANGED <<registration,epoch,enabled,probe,ping,enabledBy,env,attempts,delivery,consumed>>

Next ==
  \/ \E actor \in {"admin","kb-manager"}, endpoint \in {ApprovedEndpoint,"svc:unapproved"} :
       RegisterModel(actor,0,ProfileInput(endpoint))
  \/ \E actor \in {"admin","kb-manager"}, expected \in {epoch,epoch-1} :
       \/ StartProbeModel(actor,expected)
       \/ (\E want \in IF Scenario \in {"lifecycle","reads"} THEN BOOLEAN ELSE {TRUE} : SetModelEnabled(actor,expected,want))
  \/ \E passed \in BOOLEAN : FinishProbeModel(passed)
  \/ \E use \in {Use,IF Use = "compile-wiki" THEN "extract-graph" ELSE "compile-wiki"},
        manifest \in {Sources,{"source-A"}} : Reserve(use,manifest)
  \/ \E i \in 1..Len(attempts) :
       \/ Dispatch(i) \/ DropQueued(i) \/ Consume(i)
       \/ (\E form \in Forms : Receive(i,form))
       \/ TransportOutcome(i,"UNKNOWN")
       \/ Scenario = "retry" /\ (
          \/ TransportOutcome(i,"TEMPORARY")
          \/ (\E state \in {"NOT_RUN","CHARGED"} : Reconcile(i,state)))
  \/ DiscardResponse \/ EnvironmentNext \/ BindingNext \/ Tick
Spec == Init /\ [][Next]_vars

LedgerAndMapping ==
    /\ Len(attempts) <= MaxAttempts
    /\ Cardinality({i \in 1..Len(attempts) : attempts[i].state = "CONSUMED"}) <= 1
    /\ consumed.present =>
         /\ consumed.attempt \in 1..Len(attempts)
         /\ attempts[consumed.attempt].state = "CONSUMED" /\ consumed.mapped = Truth
    /\ \A i \in 1..Len(attempts) :
         LET a == attempts[i] IN
            /\ a.number = i /\ a.ctx.id = LogicalId /\ a.ctx.manifest = Sources
            /\ a.fee \in 0..Charge /\ (a.state = "UNKNOWN" => a.fee = FeeFor(a.ctx))

(* Scope, filter and exact public shape assertions on both read APIs. *)
AdminList(a,k,s) == ListModels(a,k,s,0,1,NoCursor)
UsableList(a,lib,k) == ListUsableModels(a,lib,k,0,1,NoCursor)
ModelAdminReads ==
    /\ \A a \in {"kb-manager","shared-manager","reader"} :
         /\ GetModel(a,ProfileId) = {} /\ AdminList(a,"",BOOLEAN) = Denied
    /\ GetModel("admin","unknown-id") = {}
    /\ IF Registered THEN
         LET records == AdminList("admin",Kind,{enabled}) IN
           /\ records.status = "OK" /\ Len(records.items) = 1 /\ ~records.cursor.present
           /\ GetModel("admin",ProfileId) = {records.items[1]}
           /\ records.items[1].profile = registration.profile
           /\ records.items[1].enabled = enabled /\ records.items[1].version = epoch /\ records.items[1].lastProbe = probe
           /\ AdminList("admin","",BOOLEAN) = records
           /\ AdminList("admin","",{~enabled}).items = <<>>
           /\ AdminList("admin","other-kind",BOOLEAN).items = <<>>
       ELSE GetModel("admin",ProfileId) = {} /\ AdminList("admin","",BOOLEAN).items = <<>>
UsableModelReads ==
    /\ \A lib \in Libraries :
         LET r == UsableList("shared-manager",lib,Kind) IN
           /\ r.status = "OK" /\ ~r.cursor.present
           /\ UsableList("shared-manager",lib,"") = r
           /\ UsableList("shared-manager",lib,"other-kind").items = <<>>
           /\ UsableList("admin",lib,"") = Denied /\ UsableList("reader",lib,"") = Denied
           /\ IF Registered /\ enabled /\ lib \in env.bindable THEN
                /\ Len(r.items) = 1
                /\ LET m == r.items[1] IN
                     /\ DOMAIN m = {"id","kind","locality","dimensions","tokenizer","maxInput","maxOutput","maxBatch"}
                     /\ m.id = ProfileId /\ m.kind = Kind /\ m.locality = registration.profile.locality
                     /\ m.dimensions = registration.profile.dimensions /\ m.tokenizer = registration.profile.tokenizer
                     /\ m.maxInput = registration.profile.maxInput /\ m.maxOutput = registration.profile.maxOutput
                     /\ m.maxBatch = registration.profile.maxBatch
              ELSE r.items = <<>>
    /\ UsableList("kb-manager","kb-a","") = UsableList("shared-manager","kb-a","")
    /\ UsableList("kb-manager","kb-b","") = Denied
    /\ UsableList("shared-manager","unknown-kb","") = Denied
    /\ ListUsableModels("shared-manager","kb-a","",101,1,NoCursor).status = "BAD_FIELD"
    /\ (enabled /\ "kb-a" \in env.bindable) =>
           ListUsableModels("shared-manager","kb-a","",1,0,NoCursor).status = "SIZE_LIMIT"

NoLibraryScopedUsableList == [](~(enabled /\ env.bindingEpoch = 1
    /\ Len(UsableList("shared-manager","kb-a",Kind).items) = 1
    /\ UsableList("shared-manager","kb-b",Kind).items = <<>>
    /\ UsableList("kb-manager","kb-b",Kind) = Denied
    /\ AdminList("kb-manager","",BOOLEAN) = Denied
    /\ Len(AdminList("admin",Kind,{TRUE}).items) = 1))
NoUsableBothLibraries == [](~(enabled /\ env.bindingEpoch = 2
    /\ \A lib \in Libraries : Len(UsableList("shared-manager",lib,Kind).items) = 1))
NoUsableRevocation == [](~(enabled /\ env.bindingEpoch = 3
    /\ UsableList("shared-manager","kb-a",Kind).items = <<>>
    /\ Len(UsableList("shared-manager","kb-b",Kind).items) = 1
    /\ Len(AdminList("admin",Kind,{TRUE}).items) = 1))
NoListedWithoutDispatch == [](~(enabled /\ Remote /\ env.external /\ env.send = {"source-A"}
    /\ Len(UsableList("shared-manager","kb-a",Kind).items) = 1
    /\ Len(attempts) = 1 /\ attempts[1].state = "QUEUED"
    /\ LET c == attempts[1].ctx IN
          ModelCurrent(c) /\ RouteAllowed(c) /\ ~AuthorizationCurrent(c) /\ ~ENABLED Dispatch(1)))
NoDisabledAdminList == [](~(Registered /\ epoch > 2 /\ ~enabled
    /\ Len(AdminList("admin",Kind,{FALSE}).items) = 1
    /\ AdminList("admin",Kind,{TRUE}).items = <<>>
    /\ UsableList("shared-manager","kb-a",Kind).items = <<>>))

EnabledByCurrentProbe == [][
    /\ (~Registered /\ registration'.present => ~enabled' /\ epoch' = 1)
    /\ (Registered => registration' = registration)
    /\ (~enabled /\ enabled' => GoodProbeForEnable /\ enabledBy' = probe /\ epoch' = epoch+1)
    /\ (enabled /\ ~enabled' => epoch' = epoch+1)]_vars
ReservedBudget == [][Len(attempts') > Len(attempts) =>
    LET a == attempts'[Len(attempts')] IN
       /\ env.feeKnown /\ Booked(attempts') <= env.feeLimit
       /\ Slots < Profile.concurrent /\ Len(attempts') <= Profile.requestsPerWindow
       /\ InputQtyOK(a.ctx)]_vars
AuthorizedDispatch == [][\A i \in 1..Len(attempts) :
    (attempts[i].state = "QUEUED" /\ attempts'[i].state = "SENT") =>
       /\ Current(attempts[i].ctx) /\ env.feeKnown /\ Booked(attempts) <= env.feeLimit
       /\ attempts'[i].deadline = Min(UpperDeadline, now+Profile.timeout)]_vars
AuthorizedConsume == [][~consumed.present /\ consumed'.present =>
    LET i == consumed'.attempt IN /\ delivery.present /\ Consumable(attempts[i],delivery)]_vars
KnownRetryBoundary == [][Len(attempts) > 0 /\ Len(attempts') > Len(attempts) =>
    LET a == attempts[Len(attempts)] b == attempts'[Len(attempts')] IN
      /\ RetryFrom(a) /\ now > a.finished /\ a.ctx = b.ctx /\ a.number # b.number
      /\ (a.state = "UNKNOWN" => Agreement /\ attempts'[a.number].fee = a.fee)]_vars

NoMappedCall == [](~(consumed.present /\ consumed.mapped = Truth))
NoReorderConsumed == [][(~consumed.present /\ consumed'.present) => delivery.items = Truth]_vars
NoAgreedRetry == [](~(Len(attempts) = 2 /\ attempts[1].state = "UNKNOWN"
                      /\ consumed.present /\ consumed.attempt = 2))
NoReconciledRetry == [](~(Len(attempts) = 2 /\ attempts[1].state = "NOT_RUN"
                          /\ consumed.present /\ consumed.attempt = 2))
NoLateReplyWithNewAttempt == [](~(Len(attempts) = 2 /\ attempts[2].state = "SENT"
                                /\ delivery.present /\ delivery.attempt = 1))
NoExpiredAttempt == [](~(Len(attempts) = 1 /\ attempts[1].state = "UNKNOWN"
                         /\ attempts[1].fee = FeeFor(attempts[1].ctx)))
=============================================================================
