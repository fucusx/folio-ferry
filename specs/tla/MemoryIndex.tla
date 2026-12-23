--------------------------- MODULE MemoryIndex -----------------------------
EXTENDS Integers, Sequences

(* 私人向量版本 §§1–3. Abstract ANN membership and real-visibility watermark,
   not vectors or ranking. A selected fact ID is the output of Memory's
   bitemporal selection, not the newest fact in a physical table. Two owners,
   three immutable fact revisions, one candidate and one online worker are
   enough to exercise key reuse, catch-up, and late results. A prepared
   physical generation can outlive the snapshot's time as the active default.
   RecallRows is an internal binding/row projection, not a wire response;
   MemoryRecall checks admission errors separately from empty matches.
   The initial generation is already verified. No worker or cleanup fairness. *)
CONSTANTS Scenario, Fault, Absent, Done
ASSUME Scenario \in {"hot", "migration", "reenable"}

VARIABLES active, latest, defaults, live, tombstones, deltas, rows, plan, candidate,
          worker, policy, proofs, switchReceipt
v == <<active, latest, defaults, live, tombstones, deltas, rows, plan, candidate,
       worker, policy, proofs, switchReceipt>>

None == 0
Versions == 7..11
PhysicalKeys == {7,9,11}
FactIds == 1..3
MemoryOf(f) == IF f = 2 THEN "bob-mem" ELSE "alice-mem"
OwnerOf(f) == IF f = 2 THEN "bob" ELSE "alice"
TextOf(f) == CASE f = 1 -> "old" [] f = 2 -> "bob" [] OTHER -> "corrected"
Owners == {"alice", "bob"}
InitialFacts == {1,2}
Snapshot(key, profile, limit, vector, state) ==
    [key |-> key, profile |-> profile, maxRecall |-> limit, vector |-> vector, state |-> state]
Row(key, profile, f) == [key |-> key, profile |-> profile, owner |-> OwnerOf(f),
                         memory |-> MemoryOf(f), fact |-> f, text |-> TextOf(f)]
Encode(key, profile, fs) == {Row(key,profile,f) : f \in fs}
AtKey(rs, key) == {r \in rs : r.key = key}
LogHead == Len(deltas)

Init ==
    /\ active = 7 /\ latest = 7
    /\ defaults = [i \in Versions |-> IF i = 7 THEN Snapshot(7,"model-1",10,TRUE,"active") ELSE Absent]
    /\ live = InitialFacts /\ tombstones = {} /\ deltas = <<>>
    /\ rows = Encode(7,"model-1",InitialFacts)
    /\ plan = Absent /\ candidate = Absent /\ worker = Absent /\ policy = "allowed" /\ switchReceipt = Absent
    /\ proofs = [k \in PhysicalKeys |-> IF k = 7 THEN "model-1" ELSE Absent]

(* `profile` abstracts the full checked encoding/layout fingerprint; an
   enabled snapshot with an absent, non-active or incompatible anchor fails
   closed rather than doing a table scan. `latest.vector` represents desired
   immediate disable, while runtime policy separately represents current model
   approval and source/host gates needed for vector work. `proofs` is the
   currently trusted physical encoding/layout evidence attached to each key. *)
ProvenBinding ==
    LET d == defaults[active]
    IN IF ~d.vector \/ ~defaults[latest].vector \/ policy # "allowed" \/ d.key \notin PhysicalKeys
       THEN None
       ELSE LET anchor == defaults[d.key]
            IN IF anchor = Absent THEN None
               ELSE IF d.state = "active" /\ anchor.state = "active" /\ anchor.key = d.key /\
                       d.profile = anchor.profile /\
                       (proofs[d.key] = d.profile \/ Fault = "trust-unproven-index")
                    THEN d.key ELSE None

SelectKey == IF Fault = "read-default-key" /\ ProvenBinding # None THEN active ELSE ProvenBinding
RecallRows(owner, selected) ==
    LET key == SelectKey
    IN IF key = None \/ selected \notin live \/ MemoryOf(selected) \in tombstones THEN {}
       ELSE {r \in rows : r.fact = selected /\ r.owner = owner /\
                           (r.key = key \/ Fault = "read-old-generation") /\
                           r.profile = defaults[active].profile}

HotUpdate(expected) ==
    /\ Scenario = "hot" /\ active = 7 /\ latest = 7 /\ expected = latest /\ policy = "allowed"
    /\ active' = 8 /\ latest' = 8
    /\ defaults' = [defaults EXCEPT ![8] = Snapshot(defaults[active].key,"model-1",9,TRUE,"active")]
    /\ UNCHANGED <<live, tombstones, deltas, rows, plan, candidate, worker, policy, proofs, switchReceipt>>

DisableVectors(expected) ==
    /\ Scenario = "reenable" /\ active = 7 /\ latest = 7 /\ expected = latest
    /\ active' = 10 /\ latest' = 10
    /\ defaults' = [defaults EXCEPT ![10] = Snapshot(None,"model-1",10,FALSE,"active")]
    /\ UNCHANGED <<live, tombstones, deltas, rows, plan, candidate, worker, policy, proofs, switchReceipt>>

Reconfigure(expected) ==
    /\ expected = latest /\ plan = Absent /\ policy = "allowed"
    /\ \/ Scenario = "migration" /\ latest = 7
       \/ Scenario = "reenable" /\ latest = 10
    /\ LET target == IF Scenario = "migration" THEN 9 ELSE 11
           profile == IF Scenario = "migration" THEN "model-2" ELSE "model-1"
       IN /\ latest' = target
          /\ defaults' = [defaults EXCEPT ![target] = Snapshot(target,profile,10,TRUE,"candidate")]
          /\ plan' = [source |-> active, target |-> target, baseSeq |-> LogHead,
                      base |-> live, profile |-> profile]
    /\ candidate' = [phase |-> "building", fence |-> 1, held |-> 1,
                     applied |-> None, visible |-> -1, verified |-> -1, searchable |-> {}]
    /\ UNCHANGED <<active, live, tombstones, deltas, rows, worker, policy, proofs, switchReceipt>>

LeaseCurrent == IF candidate = Absent THEN FALSE
                ELSE candidate.phase = "building" /\ candidate.held = candidate.fence /\ policy = "allowed"

(* Some baseline work can finish after a forgotten item is tombstoned.
   Current eligibility, rather than merely the prior scan, controls commit. *)
BuildBaseline ==
    /\ LeaseCurrent /\ candidate.applied = None
    /\ rows' = rows \cup Encode(plan.target,plan.profile,plan.base \cap live)
    /\ candidate' = [candidate EXCEPT !.applied = 1 + plan.baseSeq]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, plan,
                   worker, policy, proofs, switchReceipt>>

Reclaim ==
    /\ Scenario = "migration" /\ LeaseCurrent /\ candidate.fence = 1
    /\ candidate' = [candidate EXCEPT !.fence = 2]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows, plan, worker,
                   policy, proofs, switchReceipt>>

RenewLease ==
    /\ candidate # Absent /\ candidate.phase = "building" /\ candidate.held < candidate.fence
    /\ candidate' = [candidate EXCEPT !.held = candidate.fence]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows, plan, worker,
                   policy, proofs, switchReceipt>>

AbortCandidate ==
    /\ candidate # Absent /\ candidate.phase = "building"
    /\ candidate' = [candidate EXCEPT !.phase = "failed"]
    /\ defaults' = [defaults EXCEPT ![plan.target].state = "failed"]
    /\ UNCHANGED <<active, latest, live, tombstones, deltas, rows, plan,
                   worker, policy, proofs, switchReceipt>>

WriteFact ==
    /\ Scenario # "reenable" /\ (active = 8 \/ plan # Absent)
    /\ policy = "allowed" /\ "alice-mem" \notin tombstones /\ 3 \notin live
    /\ live' = live \cup {3}
    /\ deltas' = Append(deltas,[kind |-> "write", fact |-> 3, memory |-> "alice-mem"])
    /\ UNCHANGED <<active, latest, defaults, tombstones, rows, plan, candidate,
                   worker, policy, proofs, switchReceipt>>

Forget ==
    /\ "alice-mem" \notin tombstones
    /\ \/ Scenario = "migration" /\ plan # Absent
       \/ Scenario = "reenable" /\ latest >= 10
    /\ tombstones' = tombstones \cup {"alice-mem"}
    /\ live' = {f \in live : MemoryOf(f) # "alice-mem"}
    /\ deltas' = Append(deltas,[kind |-> "forget", fact |-> None, memory |-> "alice-mem"])
    /\ UNCHANGED <<active, latest, defaults, rows, plan, candidate, worker, policy, proofs, switchReceipt>>

ApplyDelta ==
    /\ LeaseCurrent /\ candidate.applied # None /\ candidate.applied <= LogHead
    /\ \E i \in candidate.applied..LogHead :
          /\ i = candidate.applied \/ Fault = "skip-delta"
          /\ LET d == deltas[i]
             IN CASE d.kind = "forget" -> rows' = {r \in rows : ~(r.key = plan.target /\ r.memory = d.memory)}
                  [] d.fact \in live -> rows' = rows \cup {Row(plan.target,plan.profile,d.fact)}
                  [] OTHER -> UNCHANGED rows
          /\ candidate' = [candidate EXCEPT !.applied = i + 1]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, plan, worker,
                   policy, proofs, switchReceipt>>

(* applied encodes one plus last applied so 0 is distinct from an unbuilt
   candidate. Visibility is a separate observation, not inferred from writes. *)
RefreshVisibility ==
    /\ LeaseCurrent /\ candidate.applied # None
    /\ candidate.visible < candidate.applied - 1
    /\ candidate' = [candidate EXCEPT !.visible = candidate.applied - 1,
                                      !.searchable = AtKey(rows,plan.target)]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows, plan,
                   worker, policy, proofs, switchReceipt>>

Verify ==
    /\ LeaseCurrent /\ candidate.applied = LogHead + 1 /\ candidate.visible = LogHead
    /\ candidate.searchable = Encode(plan.target,plan.profile,live)
    /\ AtKey(rows,plan.target) = candidate.searchable
    /\ candidate.verified < LogHead /\ candidate' = [candidate EXCEPT !.verified = LogHead]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows, plan,
                   worker, policy, proofs, switchReceipt>>

Activate ==
    /\ candidate # Absent /\ candidate.phase = "building" /\ policy = "allowed"
    /\ candidate.held = candidate.fence \/ Fault = "stale-activation-lease"
    /\ plan.source = active /\ plan.target = latest /\ defaults[latest].state = "candidate"
    /\ candidate.verified >= 0
    /\ \/ /\ candidate.applied = LogHead + 1 /\ candidate.verified = LogHead /\ candidate.visible = LogHead
       \/ Fault = "stale-index-proof"
    /\ active' = plan.target /\ defaults' = [defaults EXCEPT ![plan.target].state = "active"]
    /\ candidate' = [candidate EXCEPT !.phase = "active"]
    /\ proofs' = [proofs EXCEPT ![plan.target] = plan.profile]
    /\ switchReceipt' = [version |-> plan.target, head |-> LogHead]
    /\ UNCHANGED <<latest, live, tombstones, deltas, rows, plan, worker, policy>>

(* Capture the online binding and its profile before encoding. In the hot
   case this is physically 7 despite default 8. During migration the worker
   can be holding this ticket when either Forget or activation wins. *)
StartEncode ==
    /\ worker = Absent /\ 3 \in live /\ ProvenBinding # None
    /\ worker' = [fact |-> 3, owner |-> OwnerOf(3), key |-> ProvenBinding,
                   profile |-> defaults[active].profile]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows,
                   plan, candidate, policy, proofs, switchReceipt>>

CommitEncode ==
    /\ worker \notin {Absent,Done}
    /\ worker.fact \in live \/ Fault = "late-index-writer"
    /\ ProvenBinding # None /\ worker.owner = OwnerOf(worker.fact)
    /\ \/ worker.key = ProvenBinding /\ worker.profile = defaults[active].profile
       \/ Fault = "write-old-generation"
    /\ rows' = rows \cup {Row(worker.key,worker.profile,worker.fact)} /\ worker' = Done
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, plan,
                   candidate, policy, proofs, switchReceipt>>

PurgeForgotten ==
    /\ \E r \in rows : r.memory \in tombstones
    /\ rows' = {r \in rows : r.memory \notin tombstones}
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, plan,
                   candidate, worker, policy, proofs, switchReceipt>>

BlockVectors ==
    /\ Scenario = "migration" /\ candidate # Absent /\ policy = "allowed"
    /\ policy' = "blocked"
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows,
                   plan, candidate, worker, proofs, switchReceipt>>

LoseBindingProof ==
    /\ Scenario = "hot" /\ active = 8 /\ proofs[7] = "model-1"
    /\ \E invalid \in {Absent, "wrong-fingerprint"} : proofs' = [proofs EXCEPT ![7] = invalid]
    /\ UNCHANGED <<active, latest, defaults, live, tombstones, deltas, rows, plan,
                   candidate, worker, policy, switchReceipt>>

Next ==
    \/ \E e \in Versions : HotUpdate(e) \/ DisableVectors(e) \/ Reconfigure(e)
    \/ BuildBaseline \/ Reclaim \/ RenewLease \/ AbortCandidate
    \/ WriteFact \/ Forget \/ ApplyDelta \/ RefreshVisibility \/ Verify \/ Activate
    \/ StartEncode \/ CommitEncode \/ PurgeForgotten \/ BlockVectors \/ LoseBindingProof
Spec == Init /\ [][Next]_v

RangeOfDeltas == {deltas[i] : i \in DOMAIN deltas}
LedgerFacts == IF \E d \in RangeOfDeltas : d.kind = "write" THEN InitialFacts \cup {3} ELSE InitialFacts
LedgerTombstones == {d.memory : d \in {x \in RangeOfDeltas : x.kind = "forget"}}
ExpectedLive == {f \in LedgerFacts : MemoryOf(f) \notin LedgerTombstones}

AuthorityMatchesLog ==
    /\ LogHead <= 2 /\ live = ExpectedLive /\ tombstones = LedgerTombstones
    /\ active <= latest /\ defaults[active].state = "active"
    /\ IF plan = Absent THEN candidate = Absent ELSE plan.source < plan.target /\ plan.target = latest

(* Use the audited deployment meaning for each admitted snapshot, independently
   of the executable binding selector. Never scan multiple physical keys. *)
ExpectedKey == CASE active \in {7,8} -> 7 [] active = 9 -> 9 [] active = 11 -> 11 [] OTHER -> None
ExpectedProfile == IF active = 9 THEN "model-2" ELSE "model-1"
RecallUsesBinding ==
    \A owner \in Owners, f \in FactIds :
        LET actual == RecallRows(owner,f)
        IN IF ~defaults[latest].vector \/ policy # "allowed" \/ ExpectedKey = None \/
              f \notin ExpectedLive \/ OwnerOf(f) # owner \/ proofs[ExpectedKey] # ExpectedProfile
           THEN actual = {}
           ELSE actual = {r \in AtKey(rows,ExpectedKey) : r.fact = f /\ r.owner = owner /\
                                                           r.profile = ExpectedProfile}

HotReusesPhysical ==
    active = 8 => /\ defaults[8].key = 7 /\ defaults[8].maxRecall = 9
                  /\ AtKey(rows,8) = {} /\ Encode(7,"model-1",InitialFacts) \subseteq rows

SequentialCatchup ==
    [][(candidate # Absent /\ candidate' # Absent /\ candidate.applied # None /\
        candidate'.applied > candidate.applied) => candidate'.applied = candidate.applied + 1]_v

VerifiedActivation ==
    [][(switchReceipt # switchReceipt' /\ switchReceipt' # Absent) =>
        /\ active' = latest /\ active = plan.source /\ active' = plan.target
        /\ plan.target = defaults'[active'].key /\ defaults'[active'].profile = plan.profile
        /\ candidate.phase = "building" /\ candidate.held = candidate.fence /\ policy = "allowed"
        /\ candidate.applied = Len(deltas) + 1 /\ candidate.verified = Len(deltas)
        /\ candidate.visible = Len(deltas)
        /\ candidate.searchable = Encode(plan.target,plan.profile,ExpectedLive)
        /\ AtKey(rows,plan.target) = candidate.searchable]_v

FreshOnlineWrite ==
    [][(worker \notin {Absent,Done} /\ worker' = Done) =>
       /\ worker.fact \in ExpectedLive /\ worker.owner = OwnerOf(worker.fact)
       /\ worker.key = ExpectedKey /\ worker.profile = ExpectedProfile
       /\ proofs[worker.key] = ExpectedProfile
       /\ defaults[latest].vector /\ policy = "allowed"]_v

NoHotReuse ==
    [](~(active = 8 /\ worker = Done /\ RecallRows("alice",1) = {Row(7,"model-1",1)} /\
         RecallRows("alice",3) = {Row(7,"model-1",3)}))
NoCaughtUpSwitch ==
    [](~(active = 9 /\ switchReceipt.head = 2 /\ plan.baseSeq = 0 /\
         AtKey(rows,7) # {} /\ RecallRows("alice",1) = {} /\ RecallRows("alice",3) = {} /\
         RecallRows("bob",2) = {Row(9,"model-2",2)}))
NoCandidateWriteVisible ==
    [](~(active = 9 /\ switchReceipt.head = 1 /\ plan.baseSeq = 0 /\
         worker \notin {Absent,Done} /\ worker.key = 7 /\
         RecallRows("alice",3) = {Row(9,"model-2",3)}))
NoFailClosedWithoutProof ==
    [](~(active = 8 /\ proofs[7] = Absent /\ Row(7,"model-1",1) \in rows /\
         RecallRows("alice",1) = {}))
NoFreshReenable ==
    [](~(active = 11 /\ plan.source = 10 /\ tombstones = {"alice-mem"} /\
         Row(7,"model-1",1) \in rows /\ RecallRows("alice",1) = {} /\
         RecallRows("bob",2) = {Row(11,"model-1",2)}))
=============================================================================
