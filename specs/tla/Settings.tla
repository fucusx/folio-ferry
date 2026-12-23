----------------------------- MODULE Settings -----------------------------
EXTENDS Integers, FiniteSets, Sequences

CONSTANTS Scenario, MaxKb, MaxDeploy, Fault
P == INSTANCE ReadPaging

(* Bounded leaves; an absent override is distinct from explicit false or
   zero. A deployment snapshot is immutable; mutable authority, capacity,
   dependency readiness and emergency policy are not part of that snapshot. *)
Fields == <<"dense.enabled", "dense.hnswM", "fullText.enabled",
            "memory.retentionDays", "retrieval.topK">>
Paths == {Fields[i] : i \in 1..Len(Fields)}
Dense == Fields[1]  M == Fields[2]  Text == Fields[3]
Retention == Fields[4]  Top == Fields[5]
Toggles == {Dense, Text}
Builtin == [p \in Paths |-> CASE p = Dense -> FALSE [] p = Text -> TRUE
                           [] p = M -> 16 [] p = Retention -> 0 [] OTHER -> 10]
Explicit(value) == [present |-> TRUE, value |-> value]
Empty == [p \in Paths |-> [present |-> FALSE, value |-> Builtin[p]]]
LeafValues(p) == CASE p \in Toggles -> BOOLEAN [] p = M -> {16,32}
                    [] p = Retention -> {0,2} [] OTHER -> {8,10}
Overrides(p) == {Explicit(v) : v \in LeafValues(p)} \cup {Empty[p]}
Layer(base, over) == [p \in Paths |-> IF over[p].present THEN over[p].value ELSE base[p]]
Origins(baseOrigin, over, name) == [p \in Paths |->
    IF over[p].present THEN name ELSE baseOrigin[p]]
BuiltinOrigins == [p \in Paths |-> "builtin"]
Snapshot(pin, overrides, effective, origins) ==
    [pin |-> pin, over |-> overrides, values |-> effective, origins |-> origins]
BuiltinSnapshot == Snapshot(0, Empty, Builtin, BuiltinOrigins)
InitPlan == [mode |-> "NOOP", fields |-> {}, effects |-> {}, accepts |-> {}]
Entry(target, version, snapshot, plan) ==
    [snapshot |-> snapshot, plan |-> plan, planHash |-> <<target, version>>,
     audit |-> IF version = (IF target = "kb" THEN 1 ELSE 0) THEN <<>>
               ELSE [ticket |-> "private-ticket", reason |-> "private-reason"]]

Actors == {"alice", "bob"}
Subjects == Actors \cup {"config-admin", "reader", "ops", "anonymous"}
Targets == {"kb", "deployment"}
For(cmd) == IF cmd \in {"defaults", "retention", "zero", "restore-defaults"}
            THEN "deployment" ELSE "kb"
Selected == CASE Scenario = "layers" -> {"defaults", "explicit", "pin", "reset", "bad-overlap"}
              [] Scenario = "preview" -> {"hot", "explicit"}
              [] Scenario = "build" -> {"build", "restore"}
              [] OTHER -> {"retention", "zero", "restore-defaults"}

Change(cmd, base) ==
  [target |-> For(cmd), base |-> base,
   set |-> CASE cmd = "defaults" \/ cmd = "hot" -> [Empty EXCEPT ![Top] = Explicit(8)]
             [] cmd \in {"explicit", "bad-overlap"} -> [Empty EXCEPT ![Top] = Explicit(10)]
             [] cmd = "build" -> [Empty EXCEPT ![Dense] = Explicit(TRUE), ![Text] = Explicit(FALSE), ![M] = Explicit(32)]
             [] cmd = "retention" -> [Empty EXCEPT ![Retention] = Explicit(2)]
             [] cmd = "zero" -> [Empty EXCEPT ![Retention] = Explicit(0)]
             [] OTHER -> Empty,
   reset |-> IF cmd \in {"reset", "bad-overlap"} THEN {Top} ELSE {},
   pin |-> IF cmd = "pin" THEN 1 ELSE -1,
   restore |-> CASE cmd = "restore" -> 1 [] cmd = "restore-defaults" -> 0 [] OTHER -> -1,
   backfill |-> cmd = "build"]

VARIABLES deploy, kb, active, stage, restriction, personal, env, now, tickets, accepted, cert
vars == <<deploy, kb, active, stage, restriction, personal, env, now, tickets, accepted, cert>>
Latest(target) == IF target = "kb" THEN Len(kb) ELSE Len(deploy) - 1
Desired(target) == Latest(target)
Active(target) == IF target = "kb" THEN active ELSE Latest(target)
Stored(target, v) == IF target = "kb" THEN kb[v] ELSE deploy[v+1]
History(target, v) == Stored(target, v).snapshot
ActiveSnapshot(target) == History(target, Active(target))
LatestSnapshot(target) == History(target, Latest(target))

Candidate(change) ==
    IF change.restore # -1 THEN History(change.target, change.restore)
    ELSE LET old == LatestSnapshot(change.target)
             over == [p \in Paths |-> CASE p \in change.reset -> Empty[p]
                        [] change.set[p].present -> change.set[p] [] OTHER -> old.over[p]]
             pin == IF change.pin = -1 THEN old.pin ELSE change.pin
             base == IF change.target = "kb" THEN History("deployment", pin) ELSE BuiltinSnapshot
         IN Snapshot(pin, over, Layer(base.values, over),
                     Origins(base.origins, over, change.target))

Plan(change, candidate) ==
    LET before == ActiveSnapshot(change.target)
        latest == LatestSnapshot(change.target)
        changed == {p \in Paths : before.values[p] # candidate.values[p]}
        fields == changed \cup {p \in Paths : before.over[p] # candidate.over[p]
                                                 \/ before.origins[p] # candidate.origins[p]}
                   \cup (IF before.pin # candidate.pin THEN {"@deploymentVersion"} ELSE {})
        migrate == M \in changed /\ candidate.values[Dense]
        recompute == (Dense \in changed /\ candidate.values[Dense]) \/ change.backfill
        index == migrate \/ recompute
        cleanup == Retention \in changed /\ candidate.values[Retention] # 0
                   /\ (before.values[Retention] = 0
                       \/ candidate.values[Retention] < before.values[Retention])
        mode == CASE index -> "ASYNC" [] changed # {} -> "HOT"
                  [] fields # {} \/ candidate # latest -> "METADATA_ONLY" [] OTHER -> "NOOP"
    IN [mode |-> mode, fields |-> fields,
        effects |-> (IF migrate THEN {"migrate"} ELSE {})
                    \cup (IF recompute THEN {"recompute"} ELSE {})
                    \cup (IF index THEN {"reindex"} ELSE {})
                    \cup (IF change.backfill THEN {"backfill"} ELSE {})
                    \cup (IF cleanup THEN {"cleanup"} ELSE {}),
        accepts |-> (IF index THEN {"rebuild"} ELSE {})
                    \cup (IF migrate THEN {"migration"} ELSE {})
                    \cup (IF change.backfill THEN {"backfill"} ELSE {})
                    \cup (IF cleanup THEN {"cleanup"} ELSE {})]

InitialPolicy == [version |-> 1, disabled |-> {}, reason |-> "initial"]
Policy == [version |-> env.policy, disabled |-> env.disabled,
           reason |-> IF env.policy = 1 THEN "initial"
                      ELSE IF env.disabled = {} THEN "clear extra limits" ELSE "disable dense"]
Budget == env.disk
(* Trusted adapter resolves the real target and the current grants. Only KB
   manage implies KB read, not deployment config.manage or ops.manage. *)
KbManage(actor, target) == target = "kb" /\ (actor = "bob" \/ (actor = "alice" /\ env.authEpoch = 0))
KbRead(actor, target) == KbManage(actor, target) \/ (actor = "reader" /\ target = "kb")
ConfigManage(actor) == actor = "config-admin" \/ (actor = "alice" /\ Scenario \in {"layers","cleanup"})
OpsManage(actor) == actor = "ops"
CanManage(actor, target) == CASE target = "kb" -> KbManage(actor, target)
                             [] target = "deployment" -> ConfigManage(actor)
                             [] OTHER -> FALSE
AvailableValues == [p \in Paths |-> IF p \in Toggles /\ p \in (restriction \cup env.disabled)
                                        THEN FALSE ELSE kb[active].snapshot.values[p]]

(* Representative closed topology. Conflicts consult running activity, not
   graph edges. Disabled unused lanes do not block a ready search path. *)
Order == <<"authorization", "published", "denseModel", "denseLayout", "capacity",
           "fullText", "dense", "search", "archive", "backfill">>
Nodes == {Order[i] : i \in 1..Len(Order)}
PublicKbNodes == {"authorization", "published", "fullText", "dense", "search"}
AllOf(n) == CASE n = "published" \/ n = "archive" \/ n = "search" -> {"authorization"}
              [] n = "fullText" -> {"published"}
              [] n = "dense" -> {"published", "denseModel", "denseLayout"}
              [] n = "backfill" -> {"authorization", "capacity"} [] OTHER -> {}
AnyOf(n) == IF n = "search" THEN {"fullText", "dense"} ELSE {}
Conflicts(n) == CASE n = "backfill" -> {"archive"}
                  [] n = "archive" -> {"backfill"} [] OTHER -> {}
(* Host archive acquisition can fence a not-yet-committed build; the build
   remains visible but no longer owns the backfill/cutover slot. *)
Running == IF env.archive THEN {"archive"}
           ELSE IF stage = "BUILDING" THEN {"backfill"} ELSE {}
On(n, values) == CASE n = "fullText" -> values[Text]
                    [] n = "dense" -> values[Dense] [] OTHER -> TRUE
Issue(n, auth) == CASE n = "authorization" /\ ~auth -> "AUTH_REQUIRED"
                   [] n = "published" /\ ~env.source -> "SOURCE_UNAVAILABLE"
                   [] n = "denseModel" /\ ~env.model -> "MODEL_NOT_READY"
                   [] n = "denseLayout" /\ ~env.layout -> "LAYOUT_UNAVAILABLE"
                   [] n = "capacity" /\ Budget = 0 -> "CAPACITY_SHORTFALL" [] OTHER -> ""
RECURSIVE Status(_,_,_)
Status(n, values, auth) ==
    LET all == AllOf(n)  any == AnyOf(n)
        ready(k) == Status(k, values, auth) = "READY"
        possible(k) == Status(k, values, auth) \in {"READY", "WAITING"}
    IN CASE ~On(n, values) -> "OFF"
         [] Issue(n, auth) # "" -> "BLOCKED"
         [] (\E k \in all : ~possible(k)) \/ (any # {} /\ ~\E k \in any : possible(k)) -> "BLOCKED"
         [] Conflicts(n) \cap Running # {} \/ (\E k \in all : ~ready(k))
            \/ (any # {} /\ ~\E k \in any : ready(k)) -> "WAITING"
         [] OTHER -> "READY"
Resolution(code) == CASE code = "OPERATION_IN_PROGRESS" -> "wait or cancel conflicting operation"
                      [] code = "CAPACITY_SHORTFALL" -> "provide capacity"
                      [] code = "MODEL_NOT_READY" -> "probe and enable compatible model"
                      [] code = "LAYOUT_UNAVAILABLE" -> "register layout"
                      [] code = "SOURCE_UNAVAILABLE" -> "refresh source snapshot"
                      [] code = "AUTH_REQUIRED" -> "refresh authorization"
                      [] code = "POLICY_DISABLED" -> "review current emergency policy"
                      [] OTHER -> "review effective switch"
Block(feature, code, severity, chain) ==
    [feature |-> feature, code |-> code, severity |-> severity, chain |-> chain,
     resolution |-> Resolution(code)]
RECURSIVE Causes(_,_,_)
Causes(n, values, auth) ==
    CASE Status(n, values, auth) = "READY" -> {}
      [] ~On(n, values) -> {Block(n, IF (n = "fullText" /\ Text \in env.disabled)
                                        \/ (n = "dense" /\ Dense \in env.disabled)
                                     THEN "POLICY_DISABLED" ELSE "SWITCH_OFF", "HARD", <<n>>)}
      [] Issue(n, auth) # "" -> {Block(n, Issue(n, auth), "HARD", <<n>>)}
      [] OTHER ->
        LET deps == AllOf(n) \cup (IF \E k \in AnyOf(n) : Status(k, values, auth) = "READY"
                                  THEN {} ELSE AnyOf(n))
        IN {Block(n, "OPERATION_IN_PROGRESS", "WAIT", <<n,k>>) : k \in Conflicts(n) \cap Running}
           \cup UNION {{Block(n, b.code, b.severity, <<n>> \o b.chain) : b \in Causes(k, values, auth)}
                       : k \in deps}

(* Reads are pure observations at a single trusted snapshot; errors here
   model withheld payloads, not wire status mappings for hidden resources. *)
Denied == [status |-> "DENIED"]
BadField == [status |-> "BAD_FIELD"]
NoCursor == [present |-> FALSE]
ConfigHead(target) == [latest |-> Latest(target), desired |-> Desired(target),
                 active |-> Active(target), state |-> IF target = "kb" THEN stage ELSE "ACTIVE"]
HistoryVersions(target) == IF target = "kb" THEN 1..Len(kb) ELSE 0..Latest(target)
(* The opaque plan identity is the immutable stored target/version in this
   bound. Plan details are projected explicitly, not from internal audit data.
   Wire plan hashes, estimates, and per-leaf diff encoding are adapter checks. *)
PublicPlan(target, v) ==
    LET p == Stored(target, v).plan IN
      [mode |-> p.mode, fields |-> p.fields, effects |-> p.effects,
       requiresMigration |-> "migrate" \in p.effects, requiresRecompute |-> "recompute" \in p.effects,
       requiresReindex |-> "reindex" \in p.effects, requiresBackfill |-> "backfill" \in p.effects,
       destructive |-> "cleanup" \in p.effects, planHash |-> Stored(target, v).planHash]
ConfigRecord(target, version) ==
    [status |-> "OK", head |-> ConfigHead(target), target |-> target, version |-> version,
     snapshot |-> History(target, version),
     plan |-> IF Fault = "expose-plan-audit" /\ Stored(target, version).audit # <<>>
              THEN Stored(target, version) ELSE PublicPlan(target, version),
     emergency |-> IF Fault = "get-config-stale-policy" THEN InitialPolicy ELSE Policy]
OmittedVersion == -1
GetConfig(actor, target, version) ==
    IF CanManage(actor, target) \/ (Fault = "cross-target-config" /\ target = "deployment" /\ KbManage(actor,"kb")) THEN
      LET selected == IF version # OmittedVersion THEN version
                      ELSE IF Fault = "get-config-desired" THEN Desired(target) ELSE Active(target)
      IN IF selected \in HistoryVersions(target) THEN ConfigRecord(target, selected) ELSE Denied
    ELSE Denied

(* The adapter supplies incremental encoded cost (one unit per row here),
   after reserving head, policy and opaque-cursor overhead. The same nominal
   principal/delegation is used on each read by a given actor. *)
SettingsPage(rows, binding, limit, budget, cursor) ==
    IF limit \notin 0..100 THEN BadField
    ELSE IF cursor.present /\ ~P!PageCursorValid(cursor.value, binding, now)
         THEN [status |-> "CURSOR_STALE"]
    ELSE LET after == IF cursor.present THEN cursor.value.after ELSE 0
             page == P!PageSlice(rows, [i \in 1..Len(rows) |-> 1], after,
                                IF limit = 0 THEN 20 ELSE limit, budget)
         IN IF page.oversized THEN [status |-> "SIZE_LIMIT"]
            ELSE [status |-> "OK", items |-> page.items,
                  cursor |-> IF page.more THEN
                     [present |-> TRUE, value |-> P!PageCursor(binding, page.nextAfter,
                                          IF cursor.present THEN cursor.value.expiresAt ELSE now+1)]
                     ELSE NoCursor]
ListConfigVersions(actor, target, limit, budget, cursor) ==
    IF CanManage(actor, target) THEN
      LET head == ConfigHead(target)
          rows == [i \in 1..Cardinality(HistoryVersions(target)) |-> head.latest-i+1]
          page == SettingsPage(rows, <<"history", actor, "direct", target, env.authEpoch, env.policy, head>>,
                               limit, budget, cursor)
      IN IF page.status = "OK" THEN [status |-> "OK", head |-> head, items |-> page.items,
                                     cursor |-> page.cursor] ELSE page
    ELSE Denied

(* Only the representative leaves below are specified, not the complete
   service schema. Host numeric maxima are synthetic, independent of the
   memory/storage state and of the static schema. *)
SchemaVersion == "representative-schema"
GetDefaults(actor) ==
    IF actor \in Subjects \ {"anonymous"} THEN
      [status |-> "OK", schema |-> SchemaVersion,
       settings |-> IF Fault = "defaults-deployment-override" THEN ActiveSnapshot("deployment").values ELSE Builtin]
    ELSE Denied
Section(path) == CASE path \in {Dense,M} -> "dense" [] path = Text -> "fullText"
                  [] path = Retention -> "memory" [] OTHER -> "retrieval"
StaticMin(path) == CASE path = M -> 4 [] path = Retention -> 0 [] OTHER -> 1
StaticMax(path) == CASE path = M -> 64 [] path = Retention -> 36500 [] OTHER -> 100
HostMax(path) == CASE path = M -> 80 [] path = Top -> 20 [] OTHER -> 36500
FieldSpec(path) ==
    LET shape == CASE path = Dense -> "Enable dense retrieval" [] path = M -> "HNSW neighbors"
                   [] path = Text -> "Enable full-text retrieval" [] path = Top -> "Default result count"
                   [] OTHER -> "Retention days (zero means no age limit)"
        common == [path |-> path, typeName |-> IF path \in Toggles THEN "boolean" ELSE "integer",
                   description |-> shape, choices |-> <<>>]
    IN IF path \in Toggles THEN common ELSE
         [path |-> path, typeName |-> common.typeName, description |-> common.description,
          choices |-> common.choices, minimum |-> StaticMin(path),
          maximum |-> IF Fault = "describe-static-max" \/ StaticMax(path) < HostMax(path)
                      THEN StaticMax(path) ELSE HostMax(path)]
DescribeConfig(actor, target, section, limit, budget, cursor) ==
    IF ~CanManage(actor, target) THEN Denied
    ELSE IF section \in Paths THEN BadField
    ELSE LET paths == SelectSeq(Fields, LAMBDA p : (target = "deployment" \/ p # Retention)
                                                  /\ (section = "" \/ section = Section(p)))
          rows == [i \in 1..Len(paths) |-> FieldSpec(paths[i])]
          page == SettingsPage(rows, <<"describe", actor, "direct", target, section, env.authEpoch, env.policy, SchemaVersion>>,
                               limit, budget, cursor)
         IN IF page.status = "OK" THEN [status |-> "OK", schema |-> SchemaVersion, policy |-> env.policy,
                                        items |-> page.items, cursor |-> page.cursor] ELSE page
GetCapabilities(actor, target) ==
    IF KbRead(actor, target) THEN
      LET visible == IF KbManage(actor, target) THEN Nodes ELSE PublicKbNodes
          ready == {n \in visible : Status(n, AvailableValues, TRUE) = "READY"}
      IN [status |-> "OK", available |-> ready, blocked |-> visible \ ready, active |-> active, policy |-> env.policy]
    ELSE Denied
GetEmergencyPolicy(actor) ==
    IF OpsManage(actor) \/ (Fault = "ops-read-with-config" /\ ConfigManage(actor))
    THEN [status |-> "OK", policy |-> Policy] ELSE Denied

Inputs == [policy |-> Policy, budget |-> Budget, authEpoch |-> env.authEpoch,
           dependency |-> <<env.archive, env.model, env.layout, env.source>>]
ValidChange(c) ==
    /\ c.base = Latest(c.target)
    /\ \A p \in c.reset : ~c.set[p].present
    /\ c.pin = -1 \/ (c.target = "kb" /\ c.pin \in 0..Latest("deployment"))
    /\ c.restore = -1 \/ (c.restore \in (IF c.target = "kb" THEN 1 ELSE 0)..Latest(c.target)
                          /\ c.set = Empty /\ c.reset = {} /\ c.pin = -1 /\ ~c.backfill)
    /\ c.target # "kb" \/ (~c.set[Retention].present /\ Retention \notin c.reset)
CandidateValues(candidate) == [p \in Paths |->
    IF p \in env.disabled THEN FALSE ELSE candidate.values[p]]

(* This bounded topology models KB search and maintenance; deployment only
   exposes authorization/capacity. Visibility of restricted topology and root
   cause details is a trusted per-target projection, not a graph grant. *)
DeployNodes == {"authorization", "capacity"}
RestrictedCodes == {"SOURCE_UNAVAILABLE", "MODEL_NOT_READY", "LAYOUT_UNAVAILABLE",
                    "CAPACITY_SHORTFALL", "OPERATION_IN_PROGRESS", "POLICY_DISABLED"}
NoCandidate == [present |-> FALSE]
PatchCandidate(change) == [present |-> TRUE, change |-> change]
RECURSIVE Closure(_)
Closure(n) == {n} \cup UNION {Closure(k) : k \in AllOf(n) \cup AnyOf(n)}
ProjectNode(n, values, visible) ==
    [key |-> n, state |-> Status(n, values, TRUE), allOf |-> AllOf(n) \cap visible,
     anyOf |-> AnyOf(n) \cap visible, conflicts |-> Conflicts(n) \cap visible]
BlockView(b, visible) ==
    IF Fault # "explain-restricted-causes" /\
       (b.code \in RestrictedCodes \/ \E i \in 1..Len(b.chain) : b.chain[i] \notin visible)
    THEN [feature |-> b.feature, code |-> "UNAVAILABLE", severity |-> b.severity,
          chain |-> <<b.feature>>, resolution |-> ""]
    ELSE b
ExplainDependencies(actor, target, wanted, candidate) ==
    LET manage == CanManage(actor, target)
        visible == CASE target = "deployment" /\ manage -> DeployNodes
                    [] target = "kb" /\ manage -> Nodes
                    [] KbRead(actor, target) -> PublicKbNodes [] OTHER -> {}
    IN IF visible = {} \/
          (candidate.present /\ (~(manage \/ Fault = "explain-reader-candidate") \/ candidate.change.target # target))
       THEN Denied
       ELSE IF ~wanted \subseteq visible \/ (candidate.present /\ ~ValidChange(candidate.change)) THEN BadField
       ELSE LET roots == IF wanted = {} THEN visible ELSE wanted
                scope == IF Fault = "explain-ignore-wanted" THEN visible
                         ELSE (UNION {Closure(n) : n \in roots}) \cap visible
                values == IF candidate.present THEN CandidateValues(Candidate(candidate.change))
                          ELSE IF target = "kb" THEN
                            IF Fault = "explain-desired-values" THEN CandidateValues(LatestSnapshot(target))
                            ELSE AvailableValues
                          ELSE CandidateValues(ActiveSnapshot("deployment"))
                causes == UNION {Causes(n, values, TRUE) : n \in scope}
            IN [status |-> "OK", nodes |-> {ProjectNode(n, values, visible) : n \in scope},
                blockers |-> IF manage THEN causes ELSE {BlockView(b, visible) : b \in causes},
                executionOrder |-> SelectSeq(Order, LAMBDA n : n \in scope /\ Status(n, values, TRUE) = "READY"),
                policy |-> env.policy]
BuildHardReady(candidate, plan) ==
    /\ (~candidate.values[Dense] \/
         (Status("denseModel", CandidateValues(candidate), TRUE) = "READY"
          /\ Status("denseLayout", CandidateValues(candidate), TRUE) = "READY"))
    /\ (plan.mode # "ASYNC" \/ (Budget > 0 /\ env.source
         /\ (candidate.values[Dense] => Dense \notin env.disabled)))
PreviewCore(actor, c) ==
    IF ~CanManage(actor, c.target) \/ ~ValidChange(c) THEN [valid |-> FALSE]
    ELSE LET s == Candidate(c)  p == Plan(c, s)
         IN IF BuildHardReady(s, p) THEN [valid |-> TRUE, candidate |-> s, plan |-> p]
            ELSE [valid |-> FALSE]
PreviewResult(actor, c) ==
    LET core == PreviewCore(actor, c) IN
      [result |-> core, dependencies |->
        ExplainDependencies(actor, c.target, {}, PatchCandidate(c))]

NoTicket == [present |-> FALSE]
NoAccept == [present |-> FALSE]
NoCert == [version |-> 0]
Init == /\ deploy = <<Entry("deployment", 0, BuiltinSnapshot, InitPlan)>>
        /\ kb = <<Entry("kb", 1, BuiltinSnapshot, InitPlan)>>
        /\ active = 1 /\ stage = "ACTIVE" /\ restriction = {} /\ personal = TRUE
        /\ env = [policy |-> 1, disabled |-> {}, disk |-> 1, authEpoch |-> 0,
                    archive |-> FALSE, model |-> TRUE, layout |-> TRUE, source |-> TRUE,
                    observed |-> FALSE]
        /\ now = 0 /\ tickets = [a \in Actors |-> NoTicket] /\ accepted = NoAccept /\ cert = NoCert

Participants == IF Scenario = "preview" THEN Actors ELSE {"alice"}
MakeTicket(actor, c, preview) ==
    [present |-> TRUE, actor |-> actor, change |-> c, inputs |-> Inputs,
     active |-> Active(c.target), candidate |-> preview.candidate,
     plan |-> preview.plan, expiry |-> now+1]
PreviewConfig(actor, cmd) ==
    LET c == Change(cmd, Latest(For(cmd)))
        preview == PreviewCore(actor,c)
    IN /\ preview.valid
       /\ tickets' = [tickets EXCEPT ![actor] = MakeTicket(actor,c,preview)]
       /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,env,now,accepted,cert>>

PreviewMatches(t, actor, c, expected) ==
    /\ t.present /\ t.actor = actor /\ CanManage(actor, c.target) /\ c = t.change
    /\ c.base = expected /\ expected = Latest(c.target) /\ t.active = Active(c.target)
    /\ ValidChange(c) /\ t.candidate = Candidate(c) /\ t.plan = Plan(c, Candidate(c))
Disables(s) == {p \in Toggles : ~s.values[p]}
Submission(t, actor, c, expected, yes) ==
    [present |-> TRUE, ticket |-> t, actor |-> actor, change |-> c,
     expected |-> expected, confirms |-> yes]
ApplyConfig(slot, actor, c, expected, yes) ==
    LET t == tickets[slot]  p == t.plan  s == t.candidate IN
    /\ PreviewMatches(t, actor, c, expected)
    /\ Fault = "stale-preview" \/ now < t.expiry
    /\ IF Fault = "stale-preview-budget" THEN [t.inputs EXCEPT !.budget = Budget] = Inputs
       ELSE t.inputs = Inputs
    /\ BuildHardReady(s, p)
    /\ p.mode # "ASYNC" \/ Status("backfill", CandidateValues(s), TRUE) = "READY"
    /\ (IF Fault = "skip-cleanup-confirm" THEN p.accepts \ {"cleanup"} ELSE p.accepts) \subseteq yes
    /\ yes \subseteq p.accepts
    /\ p.mode = "NOOP" \/ IF c.target = "kb" THEN Len(kb) < MaxKb ELSE Latest("deployment") < MaxDeploy
    /\ tickets' = [tickets EXCEPT ![slot] = NoTicket]
    /\ accepted' = Submission(t, actor, c, expected, yes)
    /\ IF p.mode = "NOOP" THEN UNCHANGED <<deploy,kb,active,stage,restriction,personal,cert>>
       ELSE IF c.target = "deployment" THEN
         /\ deploy' = Append(deploy, Entry(c.target, Latest(c.target)+1, s, p))
         /\ personal' = IF "cleanup" \in p.effects THEN FALSE ELSE personal
         /\ UNCHANGED <<kb,active,stage,restriction,cert>>
       ELSE
         /\ kb' = Append(kb, Entry(c.target, Latest(c.target)+1, s, p)) /\ cert' = NoCert
         /\ IF p.mode = "ASYNC" THEN
             /\ active' = active /\ stage' = "BUILDING"
             /\ restriction' = restriction \cup Disables(s)
            ELSE /\ active' = Len(kb') /\ stage' = "ACTIVE" /\ restriction' = {}
         /\ UNCHANGED <<deploy,personal>>
    /\ UNCHANGED <<env,now>>

(* Verify abstracts complete build + caught-up shadow generation; Migration
   owns watermarks, shard repair and production cutover fencing. *)
VerifyBuild ==
    /\ stage = "BUILDING" /\ cert = NoCert
    /\ LET s == LatestSnapshot("kb") IN
         /\ BuildHardReady(s, kb[Len(kb)].plan)
         /\ Status("backfill", CandidateValues(s), TRUE) = "READY"
    /\ cert' = [version |-> Len(kb), inputs |-> Inputs]
    /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,env,now,tickets,accepted>>
ActivateBuild ==
    /\ stage = "BUILDING" /\ cert.version = Len(kb) /\ cert.inputs = Inputs
    /\ LET s == LatestSnapshot("kb") IN
         /\ BuildHardReady(s, kb[Len(kb)].plan)
         /\ Status("backfill", CandidateValues(s), TRUE) = "READY"
    /\ active' = Len(kb) /\ stage' = "ACTIVE" /\ cert' = NoCert /\ restriction' = {}
    /\ UNCHANGED <<deploy,kb,personal,env,now,tickets,accepted>>
FinishUnsuccessful(failure) ==
    /\ stage = "BUILDING" /\ stage' = failure /\ cert' = NoCert
    /\ restriction' = (IF Fault = "lift-on-failure" THEN {} ELSE restriction)
    /\ UNCHANGED <<deploy,kb,active,personal,env,now,tickets,accepted>>

SetEmergencyPolicy(actor, expected, disabled, confirmClear) ==
    /\ OpsManage(actor) /\ expected = env.policy /\ expected < 3
    /\ confirmClear = (disabled = {}) /\ disabled # env.disabled
    /\ env' = [env EXCEPT !.policy = @+1, !.disabled = disabled]
    /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,now,tickets,accepted,cert>>
InputsBaseline == /\ env.authEpoch = 0 /\ env.policy = 1 /\ Budget = 1
                  /\ ~env.archive /\ env.model /\ env.layout /\ env.source /\ now = 0
(* Explore each independent input change without the full powerset. *)
ChangeInputs ==
    /\ InputsBaseline
    /\ \/ /\ Scenario = "preview"
          /\ \/ env' = [env EXCEPT !.disk = 0]
             \/ env' = [env EXCEPT !.authEpoch = 1]
       \/ /\ Scenario = "build"
          /\ \/ env' = [env EXCEPT !.archive = TRUE]
             \/ env' = [env EXCEPT !.model = FALSE]
             \/ env' = [env EXCEPT !.layout = FALSE]
             \/ env' = [env EXCEPT !.source = FALSE]
    /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,now,tickets,accepted,cert>>
Tick == /\ Scenario = "preview" /\ InputsBaseline /\ now' = 1
        /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,env,tickets,accepted,cert>>

Mutations ==
  \/ \E a \in Participants, cmd \in Selected :
       /\ Scenario # "preview" \/ cmd = (IF a = "alice" THEN "hot" ELSE "explicit")
       /\ PreviewConfig(a,cmd)
  \/ \E slot \in Participants : tickets[slot].present /\
       LET c == tickets[slot].change IN
       \E a \in Participants, cmd \in IF Scenario = "preview" THEN Selected ELSE
                                           {k \in Selected : Change(k,c.base) = c} :
       \E yes \in SUBSET tickets[slot].plan.accepts :
           ApplyConfig(slot,a,Change(cmd,c.base),c.base,yes)
  \/ VerifyBuild \/ ActivateBuild \/ (\E f \in {"FAILED","CANCELLED"} : FinishUnsuccessful(f))
  \/ Scenario \in {"preview", "build"} /\ (InputsBaseline \/ env.policy = 2) /\
       (\E d \in {{}, {Dense}} : SetEmergencyPolicy("ops",env.policy,d,d = {}))
  \/ ChangeInputs \/ Tick

(* A read-only branch observes the output on any reached state, including
   the initial snapshot. The observation is terminal so no response can be
   mistaken for one delivered against a later authorization snapshot. *)
ObserveReads ==
    /\ env' = [env EXCEPT !.observed = TRUE]
    /\ UNCHANGED <<deploy,kb,active,stage,restriction,personal,now,tickets,accepted,cert>>
Next == ~env.observed /\ (Mutations \/ ObserveReads)
Spec == Init /\ [][Next]_vars

SnapshotOK(target,v) ==
    LET s == History(target,v)
        base == IF target = "kb" THEN History("deployment",s.pin) ELSE BuiltinSnapshot
    IN /\ s.pin \in 0..Latest("deployment")
       /\ DOMAIN s.over = Paths /\ \A p \in Paths : s.over[p] \in Overrides(p)
       /\ s.values = Layer(base.values,s.over)
       /\ s.origins = Origins(base.origins,s.over,target)
HeadsAndLayers ==
    /\ 1 <= active /\ active <= Len(kb) /\ Len(kb) <= MaxKb
    /\ Latest("deployment") \in 0..MaxDeploy
    /\ (stage = "ACTIVE") = (active = Len(kb))
    /\ \A v \in 1..Len(kb) : SnapshotOK("kb",v)
    /\ \A v \in 0..Latest("deployment") : SnapshotOK("deployment",v)
    /\ History("deployment",0) = BuiltinSnapshot /\ History("kb",1) = BuiltinSnapshot

RestrictionsHold ==
    /\ (stage # "ACTIVE" => (Disables(LatestSnapshot("kb")) \cap Toggles) \subseteq restriction)
    /\ \A p \in Toggles \cap (env.disabled \cup restriction) : ~AvailableValues[p]
    /\ ~personal => \E v \in 1..Latest("deployment") : "cleanup" \in deploy[v+1].plan.effects

DependenciesSound ==
    LET cap == GetCapabilities("bob","kb").available IN
     /\ ("search" \in cap) = ("authorization" \in cap /\ cap \cap {"fullText","dense"} # {})
     /\ ("dense" \in cap) => {"published","denseModel","denseLayout"} \subseteq cap
     /\ env.archive => /\ "backfill" \notin cap
                      /\ Block("backfill", "OPERATION_IN_PROGRESS", "WAIT", <<"backfill","archive">>)
                         \in Causes("backfill",AvailableValues,TRUE)

AcceptedPreview == [][(accepted' # accepted /\ accepted'.present) =>
    LET a == accepted'  t == accepted'.ticket  c == accepted'.change IN
      /\ t = tickets[a.actor] /\ ~tickets'[a.actor].present
      /\ CanManage(a.actor, c.target) /\ t.actor = a.actor /\ t.change = c /\ now < t.expiry
      /\ t.active = Active(c.target) /\ t.inputs = Inputs /\ ValidChange(c)
      /\ a.expected = Latest(c.target) /\ a.expected = c.base
      /\ t.candidate = Candidate(c) /\ t.plan = Plan(c,Candidate(c))]_vars
ConfirmedPlan == [][(accepted' # accepted /\ accepted'.present) =>
                      Plan(accepted'.change, Candidate(accepted'.change)).accepts = accepted'.confirms]_vars
HistoryAndCleanupMonotonic == [][
    /\ \A v \in 1..Len(deploy) : deploy'[v] = deploy[v]
    /\ \A v \in 1..Len(kb) : kb'[v] = kb[v]
    /\ (deploy' # deploy => UNCHANGED <<kb,active,restriction>>)
    /\ (env.disabled' # env.disabled =>
           env.policy' = env.policy+1 /\ UNCHANGED <<deploy,kb,active,stage,personal,restriction>>)
    /\ (~personal => ~personal')
    /\ (stage # "ACTIVE" /\ stage' # "ACTIVE" => restriction \subseteq restriction')]_vars
ActivationBasis == [][(active' # active /\ kb' = kb) =>
    /\ stage = "BUILDING" /\ cert.version = Len(kb) /\ cert.inputs = Inputs
    /\ active' = Latest("kb") /\ ~env.archive /\ env.model /\ env.layout /\ env.source /\ Budget > 0
    /\ Dense \notin env.disabled]_vars

(* Read invariants compare actual query outputs against the independent
   fixture grants, stored snapshots/plans, ordered fields and live state. *)
CheckConfigReadScope ==
    /\ \A a \in Subjects, t \in Targets :
         LET granted == IF t = "deployment" THEN a = "config-admin" \/
                            (a = "alice" /\ Scenario \in {"layers","cleanup"})
                        ELSE a = "bob" \/ (a = "alice" /\ env.authEpoch = 0)
             r == GetConfig(a, t, OmittedVersion)
             l == ListConfigVersions(a,t,0,5,NoCursor)
             d == DescribeConfig(a,t,"",0,5,NoCursor)
         IN IF granted THEN r.status = "OK" /\ l.status = "OK" /\ d.status = "OK"
            ELSE r = Denied /\ l = Denied /\ d = Denied
    /\ \A a \in Subjects :
         /\ GetConfig(a,"foreign-kb",OmittedVersion) = Denied
         /\ ListConfigVersions(a,"foreign-kb",0,5,NoCursor) = Denied
         /\ DescribeConfig(a,"foreign-kb","",0,5,NoCursor) = Denied
         /\ GetCapabilities(a,"foreign-kb") = Denied /\ GetCapabilities(a,"deployment") = Denied
         /\ IF a \in {"bob", "reader"} \/ (a = "alice" /\ env.authEpoch = 0) THEN
              LET cap == GetCapabilities(a,"kb") IN
                /\ DOMAIN cap = {"status","available","blocked","active","policy"}
                /\ cap.status = "OK" /\ cap.active = active /\ cap.policy = env.policy
                /\ cap.available \cup cap.blocked = (IF a = "reader" THEN PublicKbNodes ELSE Nodes)
                /\ cap.available \cap cap.blocked = {}
            ELSE GetCapabilities(a,"kb") = Denied
    /\ \A a \in Subjects : GetEmergencyPolicy(a) =
         IF a = "ops" THEN [status |-> "OK", policy |-> Policy] ELSE Denied
    /\ \A a \in Subjects : GetDefaults(a) =
         IF a = "anonymous" THEN Denied ELSE [status |-> "OK", schema |-> SchemaVersion, settings |-> Builtin]

ReaderFor(t) == IF t = "deployment" THEN "config-admin" ELSE "bob"
CheckConfigReadVersions ==
    \A t \in Targets :
      LET a == ReaderFor(t)
          omitted == GetConfig(a,t,OmittedVersion)
          l == ListConfigVersions(a,t,0,5,NoCursor)
          first == IF t = "kb" THEN 1 ELSE 0
          latest == IF t = "kb" THEN Len(kb) ELSE Len(deploy)-1
          selected == IF t = "kb" THEN active ELSE latest
          head == [latest |-> latest, desired |-> latest, active |-> selected,
                   state |-> IF t = "kb" THEN stage ELSE "ACTIVE"]
      IN /\ omitted.version = selected /\ omitted = GetConfig(a,t,selected)
         /\ GetConfig(a,t,latest+1) = Denied /\ (t = "kb" => GetConfig(a,t,0) = Denied)
         /\ l.head = head /\ l.items = [i \in 1..(latest-first+1) |-> latest-i+1] /\ ~l.cursor.present
         /\ \A v \in first..latest :
              LET r == GetConfig(a,t,v)
                  stored == IF t = "kb" THEN kb[v] ELSE deploy[v+1]
              IN /\ r.head = head /\ r.target = t /\ r.version = v /\ r.snapshot = stored.snapshot
                 /\ r.emergency = Policy
                 /\ DOMAIN r.plan = {"mode","fields","effects","requiresMigration","requiresRecompute",
                                       "requiresReindex","requiresBackfill","destructive","planHash"}
                 /\ r.plan.mode = stored.plan.mode /\ r.plan.fields = stored.plan.fields
                 /\ r.plan.effects = stored.plan.effects /\ r.plan.planHash = stored.planHash
                 /\ r.plan.requiresMigration = ("migrate" \in stored.plan.effects)
                 /\ r.plan.requiresRecompute = ("recompute" \in stored.plan.effects)
                 /\ r.plan.requiresReindex = ("reindex" \in stored.plan.effects)
                 /\ r.plan.requiresBackfill = ("backfill" \in stored.plan.effects)
                 /\ r.plan.destructive = ("cleanup" \in stored.plan.effects)

DescribePaths(d) == [i \in 1..Len(d.items) |-> d.items[i].path]
CheckDescribeReadFields ==
    LET kbFields == DescribeConfig("bob","kb","",0,5,NoCursor)
        deployFields == DescribeConfig("config-admin","deployment","",100,5,NoCursor)
        dense1 == DescribeConfig("bob","kb","dense",2,1,NoCursor)
        dense2 == DescribeConfig("bob","kb","dense",2,1,dense1.cursor)
    IN /\ kbFields.schema = deployFields.schema /\ kbFields.schema = SchemaVersion
       /\ kbFields.policy = env.policy /\ deployFields.policy = env.policy
       /\ DescribePaths(kbFields) = <<"dense.enabled","dense.hnswM","fullText.enabled","retrieval.topK">>
       /\ DescribePaths(deployFields) = Fields /\ ~kbFields.cursor.present /\ ~deployFields.cursor.present
       /\ kbFields.items[1].typeName = "boolean" /\ "maximum" \notin DOMAIN kbFields.items[1]
       /\ kbFields.items[2].typeName = "integer" /\ kbFields.items[2].minimum = 4 /\ kbFields.items[2].maximum = 64
       /\ kbFields.items[4].minimum = 1 /\ kbFields.items[4].maximum = 20
       /\ deployFields.items[4].minimum = 0 /\ deployFields.items[4].maximum = 36500
       /\ DescribePaths(DescribeConfig("bob","kb","memory",1,5,NoCursor)) = <<>>
       /\ DescribeConfig("bob","kb","dense.hnswM",1,5,NoCursor) = BadField
       /\ DescribeConfig("bob","kb","dense",101,5,NoCursor) = BadField
       /\ DescribeConfig("bob","kb","dense",2,0,NoCursor).status = "SIZE_LIMIT"
       /\ DescribePaths(dense1) = <<Dense>> /\ dense1.cursor.present
       /\ DescribePaths(dense2) = <<M>> /\ ~dense2.cursor.present
       /\ DescribeConfig("bob","kb","fullText",2,1,dense1.cursor).status = "CURSOR_STALE"
       /\ DescribeConfig("alice","kb","dense",2,1,dense1.cursor).status =
            IF env.authEpoch = 0 THEN "CURSOR_STALE" ELSE "DENIED"

NodeKeys(report) == {n.key : n \in report.nodes}
NodeState(report, key) == (CHOOSE n \in report.nodes : n.key = key).state
CheckExplainReadScope ==
    LET search == ExplainDependencies("reader","kb",{"search"},NoCandidate)
        managed == ExplainDependencies("bob","kb",{"dense"},NoCandidate)
        all == ExplainDependencies("reader","kb",{},NoCandidate)
        deployReport == ExplainDependencies("config-admin","deployment",{},NoCandidate)
        c == PatchCandidate(Change("build", Latest("kb")))
    IN /\ search.status = "OK" /\ search.policy = env.policy
       /\ NodeKeys(search) = {"authorization","published","fullText","dense","search"}
       /\ NodeKeys(managed) = {"authorization","published","denseModel","denseLayout","dense"}
       /\ NodeKeys(all) = PublicKbNodes /\ NodeKeys(deployReport) = DeployNodes
       /\ search.executionOrder = SelectSeq(<<"authorization","published","fullText","dense","search">>,
                                       LAMBDA n : n \in GetCapabilities("reader","kb").available)
       /\ \A n \in search.nodes : n.state = Status(n.key, AvailableValues, TRUE)
                                 /\ n.allOf \cup n.anyOf \cup n.conflicts \subseteq PublicKbNodes
       /\ \A b \in search.blockers : b.feature \in NodeKeys(search)
                                    /\ b.code \in {"UNAVAILABLE","SWITCH_OFF"}
                                    /\ \A i \in 1..Len(b.chain) : b.chain[i] \in PublicKbNodes
       /\ ~env.source => \E b \in search.blockers :
              b.feature = "published" /\ b.code = "UNAVAILABLE" /\ b.chain = <<"published">> /\ b.resolution = ""
       /\ ExplainDependencies("reader","kb",{"dense"},c) = Denied
       /\ ExplainDependencies("bob","deployment",{},NoCandidate) = Denied
       /\ ExplainDependencies("bob","kb",{},PatchCandidate(Change("defaults", Latest("deployment")))) = Denied
       /\ ExplainDependencies("reader","kb",{"backfill"},NoCandidate) = BadField
       /\ ExplainDependencies("ops","kb",{},NoCandidate) = Denied
       /\ ExplainDependencies("reader","foreign-kb",{},NoCandidate) = Denied

ConfigReadScope == env.observed => CheckConfigReadScope
ConfigReadVersions == env.observed => CheckConfigReadVersions
DescribeReadFields == env.observed => CheckDescribeReadFields
ExplainReadScope == env.observed => CheckExplainReadScope

NoAuthorizedSettingsReads == [](~(env.observed /\ Latest("deployment") > 0
    /\ GetConfig("config-admin","deployment",0).snapshot.values[Top] = 10
    /\ GetConfig("config-admin","deployment",OmittedVersion).snapshot.values[Top] = 8
    /\ GetDefaults("reader").settings[Top] = 10
    /\ DescribePaths(DescribeConfig("bob","kb","dense",0,5,NoCursor)) = <<Dense,M>>
    /\ GetConfig("bob","deployment",OmittedVersion) = Denied))
ConfigDuringBuildOrFailure(expected) ==
    /\ env.observed /\ stage = expected /\ env.policy > 1 /\ active = 1 /\ Latest("kb") = 2
    /\ LET selected == GetConfig("bob","kb",OmittedVersion)
           candidate == GetConfig("bob","kb",2)
       IN /\ selected.version = 1 /\ selected.snapshot.values[Text] /\ selected.plan.mode = "NOOP"
          /\ candidate.snapshot.values[Dense] /\ ~candidate.snapshot.values[Text]
          /\ candidate.plan.mode = "ASYNC" /\ candidate.plan.requiresMigration
          /\ selected.head = candidate.head /\ candidate.head.state = expected
          /\ selected.emergency = candidate.emergency /\ candidate.emergency.version = env.policy
          /\ GetEmergencyPolicy("ops").policy = candidate.emergency
NoConfigDuringBuild == [](~ConfigDuringBuildOrFailure("BUILDING"))
NoConfigAfterFailure == [](~ConfigDuringBuildOrFailure("FAILED"))
NoScopedCandidateDiagnostic == [](~(env.observed /\ stage = "BUILDING" /\ env.disabled = {}
    /\ LET c == Change("build", Latest("kb"))
           current == ExplainDependencies("reader","kb",{"dense","fullText"},NoCandidate)
           evaluated == ExplainDependencies("bob","kb",{"dense"},PatchCandidate(c))
       IN /\ NodeState(current,"dense") = "OFF" /\ NodeState(evaluated,"dense") = "READY"
          /\ NodeState(current,"fullText") = "OFF" /\ ActiveSnapshot("kb").values[Text]
          /\ "denseModel" \in NodeKeys(evaluated) /\ "denseModel" \notin NodeKeys(current)
          /\ PreviewResult("bob",c).result.valid
          /\ NodeState(PreviewResult("bob",c).dependencies,"dense") = "READY"
          /\ ExplainDependencies("reader","kb",{"dense"},PatchCandidate(c)) = Denied))
NoRedactedDependencyCause == [](~(env.observed /\ ~env.source
    /\ LET search == ExplainDependencies("reader","kb",{"search"},NoCandidate)
           managed == ExplainDependencies("bob","kb",{"search"},NoCandidate)
       IN /\ \E b \in search.blockers : b.feature = "search" /\ b.code = "UNAVAILABLE"
                                         /\ b.chain = <<"search">> /\ b.resolution = ""
          /\ \E b \in managed.blockers : b.feature = "search" /\ b.code = "SOURCE_UNAVAILABLE"
                                          /\ b.chain = <<"search","fullText","published">>))
NoRevokedSettingsRead == [](~(env.observed /\ env.authEpoch = 1
    /\ GetConfig("alice","kb",OmittedVersion) = Denied /\ DescribeConfig("alice","kb","",1,5,NoCursor) = Denied
    /\ ListConfigVersions("alice","kb",1,5,NoCursor) = Denied /\ GetCapabilities("alice","kb") = Denied
    /\ GetConfig("bob","kb",OmittedVersion).status = "OK" /\ GetDefaults("alice").status = "OK"))

NoAsyncActivation == []( ~(active > 1 /\ stage = "ACTIVE" /\ History("kb",active).values[Dense]) )
NoPinnedReset == []( ~(Latest("deployment") = 1 /\ active = 4
                       /\ History("kb",2).over[Top] = Explicit(10) /\ History("kb",2).pin = 0
                       /\ History("kb",3).pin = 1 /\ History("kb",3).over[Top] = Explicit(10)
                       /\ History("kb",4).over[Top] = Empty[Top] /\ History("kb",4).values[Top] = 8) )
NoFailedRollback == []( ~(stage = "ACTIVE" /\ active = 3 /\ kb[2].plan.mode = "ASYNC"
                           /\ kb[3].snapshot = kb[1].snapshot /\ kb[3].plan.mode = "METADATA_ONLY") )
NoCleanupThenZero == []( ~(~personal /\ Latest("deployment") = 2
                            /\ ActiveSnapshot("deployment").over[Retention] = Explicit(0)) )
NoCleanupThenRestore == []( ~(~personal /\ Latest("deployment") = 2
                               /\ ActiveSnapshot("deployment") = BuiltinSnapshot) )
=============================================================================
