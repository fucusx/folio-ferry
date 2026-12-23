------------------------------- MODULE MemoryRecall --------------------------
EXTENDS Integers, Sequences, FiniteSets

(* content.proto MemoryService.Recall / RecallRequest / MemoryResult,
   docs/业务契约 §6 and docs/私人向量版本 §2. End-to-end bounded vector read.
   Memory models creation/correction and independent team drafts; MemoryIndex
   models construction, verification and activation of physical bindings.
   Here those boundaries supply committed periods, complete current source
   decisions and evidence of a verified binding. One request, five memory IDs,
   six immutable facts, one environment change per execution. The three
   schedules vary request parameters/HOT, binding state, or current disclosure
   inputs. Candidate search is an exact finite match/score oracle on synthetic
   rows, including a residual pending row. No claims about ANN coverage,
   score computation, adapter atomicity, telemetry, transport, retries, or
   reclaiming bytes already released. The release step is atomic with its
   current checks; a failed guard discards the whole batch. RELEASE_REJECTED
   denotes stale prepared content, not a wire status. *)
CONSTANTS Scenario, Fault, None
ASSUME Scenario \in {"query", "binding", "guard"}
VARIABLES event, held, reply
v == <<event, held, reply>>

Actors == {"alice", "alice-agent", "bob"}
Owner(actor) == IF actor = "alice-agent" THEN "alice" ELSE actor
MemoryOwner(m) == IF m = "z" THEN "bob" ELSE "alice"
Clock == IF event = "clock" THEN 7 ELSE 6
OpenEnd == 10
ReviewDays == 4
RetentionDays == 5
(* Each source decision folds publication/pinning, evidence completeness,
   source-library memory policy and current read authorization. *)
AllSources == {"source-1", "source-2"}
Sources == CASE event = "revoke-source" -> AllSources \ {"source-1"}
             [] event = "revoke-added-source" -> AllSources \ {"source-2"}
             [] OTHER -> AllSources
OwnerGrant(actor) == ~(actor = "alice-agent" /\ event = "revoke-grant")
MemoryEnabled == event # "disable-memory"
Forgotten == IF event = "forget" THEN {"a"} ELSE {}

Period(lo, hi, f) == [lo |-> lo, hi |-> hi, fact |-> f]
Snapshot(at, periods) == [at |-> at, periods |-> periods]
History(m) ==
    IF m = "a" THEN <<Snapshot(3,{Period(1,OpenEnd,1)}),
                       Snapshot(5,{Period(1,2,1), Period(2,4,2), Period(4,OpenEnd,1)})>>
    ELSE <<Snapshot(3,{Period(1,8,CASE m = "b" -> 3 [] m = "c" -> 4 [] m = "d" -> 6 [] OTHER -> 5)})>>
RecordedObservation(m) == IF m = "b" THEN 2 ELSE 3
Fact(text, state, accepted, refs, openEnded) ==
    [text |-> text, state |-> state, at |-> accepted, refs |-> refs, openEnded |-> openEnded]
Facts == <<Fact("old", "ACTIVE", 3, {"source-1"}, TRUE),
           Fact("correction", "ACTIVE", 5, AllSources, FALSE),
           Fact("second", "ACTIVE", 3, {}, FALSE), Fact("third", "ACTIVE", 3, {}, FALSE),
           Fact("other owner", "ACTIVE", 3, {}, FALSE), Fact("pending", "PENDING", 3, {}, FALSE)>>

(* Deployment 8 uses the same physical rows as deployment 7. Limits 3 and 2
   are scaled fixtures, not deployment defaults. Prepared version 9 has a
   different encoding fingerprint. The adapter supplies AnchorProof only
   after checking activated/self-referencing preparation, runtime approval,
   layout and full encoding fingerprint. Publication is an input, not
   verification of migration. Legacy key 6 cannot be searched. *)
Active == CASE event = "hot" -> 8 [] event = "rebind" -> 9 [] OTHER -> 7
SnapshotBinding == [key |-> IF event = "unavailable" THEN None ELSE IF Active = 9 THEN 9 ELSE 7,
                    profile |-> IF Active = 9 THEN "model-2" ELSE "model-1"]
AnchorProof == CASE event = "unproven" -> None
                 [] event = "incompatible" -> [SnapshotBinding EXCEPT !.profile = "wrong"]
                 [] OTHER -> SnapshotBinding
Binding ==
    IF Fault = "scan-without-binding" /\ event = "unproven" THEN SnapshotBinding
    ELSE IF event = "disable-vector" \/ SnapshotBinding.key = None \/ AnchorProof # SnapshotBinding
         THEN None
         ELSE IF Fault = "read-default-key" THEN [SnapshotBinding EXCEPT !.key = Active]
              ELSE SnapshotBinding
MaxRecall == IF Active = 8 /\ Fault # "ignore-hot-limit" THEN 2 ELSE 3

Row(key, profile, m, f, score) ==
    [key |-> key, profile |-> profile, owner |-> MemoryOwner(m), memory |-> m, fact |-> f, score |-> score]
Rows == <<Row(7,"model-1","a",1,90), Row(7,"model-1","a",2,60),
          Row(7,"model-1","b",3,70), Row(7,"model-1","c",4,70), Row(7,"model-1","z",5,100),
          Row(7,"wrong","c",4,110), Row(6,"model-1","a",1,120),
          Row(9,"model-2","a",1,90), Row(9,"model-2","a",2,60),
          Row(9,"model-2","b",3,70), Row(9,"model-2","c",4,70), Row(9,"model-2","z",5,100),
          Row(7,"model-1","d",6,95), Row(9,"model-2","d",6,95)>>
Match(term, i) ==
    CASE term = "mixed" -> TRUE
      [] term = "foreign-only" -> Rows[i].memory = "z"
      [] term = "legacy-only" -> i = 7
      [] term = "a-only" -> Rows[i].memory = "a"
      [] term = "b-only" -> Rows[i].memory = "b"
      [] OTHER -> FALSE

ResolveTime(t) == IF t = 0 THEN Clock ELSE t
Selected(m, q) ==
    LET h == History(m)
        known == IF Fault = "ignore-known-at" THEN Clock ELSE q.knownAt
        valid == IF Fault = "ignore-valid-at" THEN Clock ELSE q.validAt
        snapshots == {s \in DOMAIN h : h[s].at <= known}
    IN IF snapshots = {} THEN None
       ELSE LET s == CHOOSE j \in snapshots : \A k \in snapshots : k <= j
                periods == {p \in h[s].periods : p.lo <= valid /\ valid < p.hi}
            IN IF periods = {} THEN None
               ELSE [slot |-> s, period |-> CHOOSE p \in periods : TRUE]

ReviewAt(p) == LET f == Facts[p.fact] IN
    IF f.state = "ACTIVE" /\ (IF Fault = "review-from-slice" THEN p.hi = OpenEnd ELSE f.openEnded)
    THEN f.at + ReviewDays ELSE 0
CurrentFactOK(m, p, final) ==
    /\ m \notin Forgotten \/ (final /\ Fault = "release-forgotten")
    /\ Clock < RecordedObservation(m) + RetentionDays \/ (final /\ Fault = "release-expired")
    /\ Facts[p.fact].refs \subseteq Sources \/ (final /\ Fault = "release-revoked-source")
    /\ Facts[p.fact].state = "ACTIVE" \/ Fault = "include-pending"
    /\ ReviewAt(p) = 0 \/ Clock < ReviewAt(p) \/ (final /\ Fault = "release-stale")

Payload(m, selected) ==
    LET h == History(m)
        p == selected.period
        s == selected.slot
        f == Facts[p.fact]
    IN [memory |-> m, version |-> Len(h), factVersion |-> p.fact, text |-> f.text, state |-> f.state,
        validFrom |-> p.lo, validTo |-> IF p.hi = OpenEnd THEN 0 ELSE p.hi,
        recordedAt |-> h[s].at, recordedUntil |-> IF s < Len(h) THEN h[s+1].at ELSE 0,
        evidence |-> f.refs, reviewAt |-> ReviewAt(p)]

OwnerMatch(actual, trusted) == actual = trusted \/ Fault = "skip-owner"
Probe(q) ==
    {i \in DOMAIN Rows :
        /\ OwnerMatch(Rows[i].owner, Owner(q.actor))
        /\ Rows[i].key = q.binding.key \/ Fault = "scan-legacy"
        /\ Rows[i].profile = q.binding.profile \/ Fault = "skip-profile"
        /\ Match(q.term,i)}
Eligible(i, q, final) ==
    LET r == Rows[i]
        s == Selected(r.memory,q)
    IN IF s = None THEN FALSE
       ELSE /\ OwnerMatch(MemoryOwner(r.memory), Owner(q.actor))
            /\ r.fact = s.period.fact \/ Fault = "skip-fact-version"
            /\ CurrentFactOK(r.memory,s.period,final)

Better(i,j) == Rows[i].score > Rows[j].score \/ (Rows[i].score = Rows[j].score /\ i < j)
RECURSIVE Top(_,_)
Top(candidates, k) ==
    IF k = 0 \/ candidates = {} THEN <<>>
    ELSE LET first == CHOOSE i \in candidates : \A j \in candidates \ {i} : Better(i,j)
         IN <<first>> \o Top(candidates \ {first},k-1)
PreparedOrder(q, candidates) ==
    LET eligible == {i \in candidates : Eligible(i,q,FALSE)}
    IN IF Fault = "rank-before-filter" THEN SelectSeq(Top(candidates,q.limit), LAMBDA i : i \in eligible)
       ELSE Top(eligible,q.limit)

Failure(code) == [code |-> code, items |-> <<>>, validAt |-> 0, knownAt |-> 0]
Successful(q, items) == [code |-> "OK", items |-> items, validAt |-> q.validAt, knownAt |-> q.knownAt]
Prepared(actor, term, valid, known, top) ==
    LET q == [actor |-> actor, term |-> term, validAt |-> ResolveTime(valid), knownAt |-> ResolveTime(known),
              requested |-> top, limit |-> IF top = 0 \/ Fault = "ignore-explicit-top-k" THEN MaxRecall ELSE top,
              binding |-> Binding, deployment |-> Active, at |-> Clock]
        code == CASE top > MaxRecall /\ Fault # "accept-above-limit" -> "INVALID_ARGUMENT"
                  [] ~OwnerGrant(actor) -> "PERMISSION_DENIED"
                  [] ~MemoryEnabled \/ (q.binding = None /\ Fault # "unproven-as-empty") -> "FAILED_PRECONDITION"
                  [] OTHER -> "OK"
        pool == IF code # "OK" \/ q.binding = None THEN {} ELSE Probe(q)
        order == IF code # "OK" THEN <<>> ELSE PreparedOrder(q,pool)
        items == [j \in DOMAIN order |-> LET m == Rows[order[j]].memory IN Payload(m,Selected(m,q))]
    IN [request |-> q, pool |-> pool, order |-> order,
        result |-> IF code = "OK" THEN Successful(q,items) ELSE Failure(code)]

Init == /\ event = "steady" /\ held = None /\ reply = None
Change ==
    /\ event = "steady"
    /\ event' \in CASE Scenario = "query" -> {"hot"}
                     [] Scenario = "binding" -> {"unavailable", "unproven", "incompatible", "disable-vector", "rebind"}
                     [] OTHER -> {"forget", "revoke-source", "revoke-added-source", "revoke-grant",
                                  "clock", "disable-memory"}
    /\ UNCHANGED <<held,reply>>

Times == CASE Scenario = "query" -> {<<0,0>>, <<2,4>>, <<2,5>>, <<4,5>>, <<2,2>>}
           [] Scenario = "guard" -> {<<2,4>>, <<2,5>>, <<1,5>>}
           [] OTHER -> {<<2,4>>}
Terms == CASE Scenario = "query" -> {"mixed", "foreign-only", "legacy-only"}
           [] Scenario = "binding" -> {"mixed"}
           [] OTHER -> {"a-only", "b-only"}
Capture ==
    /\ held = None
    /\ \E actor \in (IF Scenario = "query" THEN Actors ELSE {"alice-agent"}),
          times \in Times, term \in Terms, top \in (IF Scenario = "query" THEN 0..4 ELSE {0}) :
          held' = Prepared(actor,term,times[1],times[2],top)
    /\ UNCHANGED <<event,reply>>

ReleaseResult(ticket) ==
    LET q == ticket.request
    IN CASE ticket.result.code # "OK" -> ticket.result
         [] ~OwnerGrant(q.actor) /\ Fault # "release-revoked-grant" -> Failure("PERMISSION_DENIED")
         [] (~MemoryEnabled /\ Fault # "release-disabled-memory") \/ Binding = None -> Failure("FAILED_PRECONDITION")
         [] q.binding # Binding /\ Fault # "release-rebound" -> Failure("RELEASE_REJECTED")
         [] \E j \in DOMAIN ticket.order :
                 LET i == ticket.order[j]
                     m == Rows[i].memory
                 IN IF ~Eligible(i,q,TRUE) THEN TRUE
                    ELSE Payload(m,Selected(m,q)) # ticket.result.items[j]
             -> Failure("RELEASE_REJECTED")
         [] OTHER -> ticket.result

Release == /\ held # None /\ reply = None /\ reply' = ReleaseResult(held) /\ UNCHANGED <<event,held>>
Next == Change \/ Capture \/ Release
Spec == Init /\ [][Next]_v

(* Audit the operation, not just the adapters: independent expected active
   keys/limits, two-dimensional interval containment, cardinality and rank
   of eligible rows, and the exact response at the final release instant. *)
ExpectedKey == IF event = "rebind" THEN 9 ELSE 7
ExpectedProfile == IF event = "rebind" THEN "model-2" ELSE "model-1"
HasBinding == event \notin {"unavailable", "unproven", "incompatible", "disable-vector"}
ExpectedCap == IF event = "hot" THEN 2 ELSE 3
ExpectedCode(q) ==
    CASE q.requested > ExpectedCap -> "INVALID_ARGUMENT"
      [] q.actor = "alice-agent" /\ event = "revoke-grant" -> "PERMISSION_DENIED"
      [] ~HasBinding \/ event = "disable-memory" -> "FAILED_PRECONDITION"
      [] OTHER -> "OK"

Captured == held = None /\ held' # None
AdmissionContract ==
    [][Captured =>
        LET q == held'.request
            code == ExpectedCode(q)
        IN /\ held'.result.code = code
           /\ IF code # "OK"
              THEN /\ held'.result = Failure(code) /\ held'.pool = {} /\ held'.order = <<>>
              ELSE /\ q.binding = [key |-> ExpectedKey, profile |-> ExpectedProfile]
                   /\ q.limit = (IF q.requested = 0 THEN ExpectedCap ELSE q.requested)
                   /\ q.deployment = Active]_v

AuthorizedPartition(q) ==
    {i \in DOMAIN Rows : /\ Rows[i].owner = Owner(q.actor) /\ Rows[i].key = ExpectedKey
                        /\ Rows[i].profile = ExpectedProfile /\ Match(q.term,i)}
ProbeContract == [][(Captured /\ held'.result.code = "OK") =>
                         held'.pool = AuthorizedPartition(held'.request)]_v

DisclosableSlices(i, q) ==
    LET r == Rows[i]
        m == r.memory
        h == History(m)
    IN IF MemoryOwner(m) # Owner(q.actor) \/ m \in Forgotten \/
          Clock >= RecordedObservation(m) + RetentionDays \/ Facts[r.fact].state # "ACTIVE" \/
          ~(Facts[r.fact].refs \subseteq Sources) THEN {}
       ELSE UNION {
            {[slot |-> s, period |-> p] : p \in {p \in h[s].periods :
               /\ p.lo <= q.validAt /\ q.validAt < p.hi /\ p.fact = r.fact
               /\ ~Facts[r.fact].openEnded \/ Clock < Facts[r.fact].at + ReviewDays}}
           : s \in {s \in DOMAIN h : /\ h[s].at <= q.knownAt
                                    /\ IF s = Len(h) THEN TRUE ELSE q.knownAt < h[s+1].at}}

RankingContract ==
    [][(Captured /\ held'.result.code = "OK") =>
        LET q == held'.request
            fit == {i \in AuthorizedPartition(q) : DisclosableSlices(i,q) # {}}
            k == IF q.requested = 0 THEN ExpectedCap ELSE q.requested
            order == held'.order
            items == held'.result.items
        IN /\ held'.result = Successful(q,items)
           /\ Len(order) = IF Cardinality(fit) <= k THEN Cardinality(fit) ELSE k
           /\ DOMAIN items = DOMAIN order
           /\ \A j \in DOMAIN order :
                 LET i == order[j] IN
                     /\ i \in fit /\ \A l \in DOMAIN order \ {j} : order[l] # i
                     /\ j = 1 + Cardinality({x \in fit : Rows[x].score > Rows[i].score \/
                                                  (Rows[x].score = Rows[i].score /\ x < i)})
                     /\ \E s \in DisclosableSlices(i,q) : items[j] = Payload(Rows[i].memory,s)
                     /\ LET f == Facts[Rows[i].fact] IN
                        items[j].reviewAt = (IF f.openEnded THEN f.at + ReviewDays ELSE 0)]_v

Released == reply = None /\ reply' # None
ReleaseContract ==
    [][Released =>
        LET q == held.request
            staged == held.result
        IN IF staged.code # "OK" THEN reply' = staged
           ELSE IF ~OwnerGrant(q.actor) THEN reply' = Failure("PERMISSION_DENIED")
           ELSE IF ~HasBinding \/ event = "disable-memory" THEN reply' = Failure("FAILED_PRECONDITION")
           ELSE IF q.binding # [key |-> ExpectedKey, profile |-> ExpectedProfile] \/
                   (\E j \in DOMAIN held.order :
                        LET i == held.order[j] IN
                            \/ i \notin AuthorizedPartition(q)
                            \/ \A s \in DisclosableSlices(i,q) : staged.items[j] # Payload(Rows[i].memory,s))
                THEN reply' = Failure("RELEASE_REJECTED")
                ELSE reply' = staged]_v

ReturnedFacts(r) == [j \in DOMAIN r.items |-> r.items[j].factVersion]
NoHistoricalRanking ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 0 /\ event = "steady" /\
         held.request.knownAt = 4 /\ held.request.validAt = 2 /\ reply'.code = "OK" /\
         ReturnedFacts(reply') = <<1,3,4>> /\ reply'.items[1].version = 2 /\ reply'.items[1].recordedUntil = 5)]_v
NoCorrectedRanking ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 0 /\ event = "steady" /\
         held.request.knownAt = 5 /\ held.request.validAt = 2 /\ reply'.code = "OK" /\
         ReturnedFacts(reply') = <<3,4,2>> /\ reply'.items[3].validTo = 4)]_v
NoExclusiveValidEnd ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 0 /\ event = "steady" /\
         held.request.knownAt = 5 /\ held.request.validAt = 4 /\ reply'.code = "OK" /\
         ReturnedFacts(reply') = <<1,3,4>> /\ reply'.items[1].validFrom = 4)]_v
NoHotReuse ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 0 /\
         held.request.deployment = 8 /\ held.request.binding.key = 7 /\
         reply'.code = "OK" /\ <<reply'.validAt,reply'.knownAt>> = <<6,6>> /\ ReturnedFacts(reply') = <<1,3>>)]_v
NoInFlightHotReuse ==
    [][~(Released /\ event = "hot" /\ held.request.term = "mixed" /\ held.request.requested = 0 /\
         held.request.deployment = 7 /\ held.request.binding.key = 7 /\
         reply'.code = "OK" /\ ReturnedFacts(reply') = <<1,3,4>>)]_v
NoExplicitSmallTopK ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 1 /\
         held.request.knownAt = 5 /\ held.request.validAt = 2 /\
         reply'.code = "OK" /\ ReturnedFacts(reply') = <<3>>)]_v
NoAboveHotLimit ==
    [][~(Released /\ held.request.term = "mixed" /\ held.request.requested = 3 /\
         held.request.deployment = 8 /\ reply' = Failure("INVALID_ARGUMENT"))]_v
NoAuthorizedEmpty ==
    [][~(Released /\ held.request.term = "foreign-only" /\ held.request.actor = "alice-agent" /\
         held.request.knownAt = 4 /\ reply' = Successful(held.request,<<>>))]_v
NoLegacyOnlyEmpty ==
    [][~(Released /\ held.request.term = "legacy-only" /\ held.request.actor = "alice" /\
         held.request.knownAt = 4 /\ reply' = Successful(held.request,<<>>))]_v
NoUnprovenError ==
    [][~(Released /\ event = "unproven" /\ held.request.binding = None /\
         held.result.code = "FAILED_PRECONDITION" /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoIncompatibleError ==
    [][~(Released /\ event = "incompatible" /\ held.request.binding = None /\
         held.result.code = "FAILED_PRECONDITION" /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoUnavailableError ==
    [][~(Released /\ event = "unavailable" /\ held.request.binding = None /\
         held.result.code = "FAILED_PRECONDITION" /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoDisabledVectorError ==
    [][~(Released /\ event = "disable-vector" /\ held.request.binding = None /\
         held.result.code = "FAILED_PRECONDITION" /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoBindingLossAfterCapture ==
    [][~(Released /\ event = "unproven" /\ held.result.code = "OK" /\
         Len(held.result.items) > 0 /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoFreshRebind ==
    [][~(Released /\ held.request.deployment = 9 /\ held.request.binding.key = 9 /\
         reply'.code = "OK" /\ ReturnedFacts(reply') = <<1,3,4>>)]_v

HeldFact(f) == IF held = None THEN FALSE ELSE
    held.result.code = "OK" /\ ReturnedFacts(held.result) = <<f>>
NoHistoricalForgetGuard ==
    [][~(Released /\ event = "forget" /\ HeldFact(1) /\ held.request.knownAt = 4 /\
         reply' = Failure("RELEASE_REJECTED"))]_v
NoFreshForgottenHistory ==
    [][~(Released /\ event = "forget" /\ held.request.term = "a-only" /\ held.request.knownAt = 4 /\
         held.result = Successful(held.request,<<>>) /\ reply' = held.result)]_v
NoRevokedSourceGuard ==
    [][~(Released /\ event = "revoke-source" /\ HeldFact(1) /\ reply' = Failure("RELEASE_REJECTED"))]_v
NoRevokedAddedSourceGuard ==
    [][~(Released /\ event = "revoke-added-source" /\ HeldFact(2) /\ reply' = Failure("RELEASE_REJECTED"))]_v
NoIndependentSourceSurvives ==
    [][~(Released /\ event = "revoke-added-source" /\ HeldFact(1) /\ reply' = held.result)]_v
NoRevokedGrantGuard ==
    [][~(Released /\ event = "revoke-grant" /\ HeldFact(1) /\ reply' = Failure("PERMISSION_DENIED"))]_v
NoReviewGuard ==
    [][~(Released /\ event = "clock" /\ HeldFact(1) /\ held.request.at = 6 /\
         reply' = Failure("RELEASE_REJECTED"))]_v
NoSplitReviewGuard ==
    [][~(Released /\ event = "clock" /\ HeldFact(1) /\ held.request.at = 6 /\
         <<held.request.validAt,held.request.knownAt>> = <<1,5>> /\ held.result.items[1].validTo = 2 /\
         held.result.items[1].reviewAt = 7 /\ reply' = Failure("RELEASE_REJECTED"))]_v
NoFreshSplitStale ==
    [][~(Released /\ event = "clock" /\ held.request.at = 7 /\ held.request.term = "a-only" /\
         <<held.request.validAt,held.request.knownAt>> = <<1,5>> /\ reply' = Successful(held.request,<<>>))]_v
NoRetentionGuard ==
    [][~(Released /\ event = "clock" /\ HeldFact(3) /\ held.request.at = 6 /\
         reply' = Failure("RELEASE_REJECTED"))]_v
NoDisableGuard ==
    [][~(Released /\ event = "disable-memory" /\ HeldFact(1) /\ reply' = Failure("FAILED_PRECONDITION"))]_v
NoRebindGuard ==
    [][~(Released /\ event = "rebind" /\ held.request.deployment = 7 /\ held.result.code = "OK" /\
         Len(held.result.items) > 0 /\ reply' = Failure("RELEASE_REJECTED"))]_v
=============================================================================
