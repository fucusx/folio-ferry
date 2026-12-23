------------------------------- MODULE Memory -------------------------------
EXTENDS Integers, Sequences

(* content.proto MemoryService; 业务契约 §6. Each successful mutation is a
   short transaction. One server-issued ID, two representative closed/open
   intervals, two independently checked evidence refs, and one independent
   target collection. Invalid requests that do not change state are stutters.
   `now` is the transaction clock, not caller data; storage and wall clocks
   share units but neither knownAt nor validAt controls the clock. Retention is
   measured from the original observation's server-recorded time; open-ended
   review is from the selected fact's acceptance. `sources` is the live intersection
   of published/pinned source revisions, source-library memory policy, complete
   evidence and current read authorization. Each read is evaluated at its final
   release boundary. The Recall projection here probes lifecycle eligibility
   with and without ANN membership; it is not a public fallback path. See
   MemoryRecall for the externally checked vector Recall. No cleanup, job,
   or clock fairness; no transport, pagination/ranking, Unicode, or
   request-receipt simulation. *)
CONSTANTS Scenario, Fault, None, Idle, Done
ASSUME Scenario \in {"timeline", "sources", "retention", "consolidation"}

VARIABLES now, observation, head, history, facts, tombstone, ann, lease, draft,
          enabled, sources, destination, approval
v == <<now, observation, head, history, facts, tombstone, ann, lease, draft,
       enabled, sources, destination, approval>>

OpenEnd == 10
ClockBound == IF Scenario = "retention" THEN 9 ELSE 7
ReviewDays == 2
RetentionDays == IF Scenario = "retention" THEN 4 ELSE 0
Evidence == {"handbook@1", "policy@2"}
InitialEvidence == IF Scenario = "sources" THEN {"handbook@1"} ELSE {}
AddedEvidence == IF Scenario = "sources" THEN {"policy@2"} ELSE {}
Owner == "owner"
Actors == {Owner, "owner-agent", "other"}
Principal(a) == IF a = "owner-agent" THEN Owner ELSE a
EvidenceOK(refs) == refs \subseteq sources
RecordedRetention == RetentionDays = 0 \/ now < observation.at + RetentionDays
Retained == IF Fault = "retention-from-valid" /\ RetentionDays > 0
            THEN now < observation.observed + RetentionDays ELSE RecordedRetention

Init ==
    /\ now = 4 /\ observation = None /\ head = 0 /\ history = <<>>
    /\ facts = <<>> /\ tombstone = FALSE /\ ann = {}
    /\ lease = Idle /\ draft = None /\ enabled = TRUE /\ sources = Evidence
    /\ destination = "writable" /\ approval = None

Period(lo, hi, fact) == [lo |-> lo, hi |-> hi, fact |-> fact]
Contains(p, t) == p.lo <= t /\ t < p.hi
Overlaps(p, lo, hi) == p.lo < hi /\ lo < p.hi
Slice(ps, t) == LET matches == {p \in ps : Contains(p,t)}
                IN IF matches = {} THEN None ELSE CHOOSE p \in matches : TRUE
Current == history[Len(history)].periods
Fact(text, status, origin, refs, openEnded) ==
    [text |-> text, status |-> status, origin |-> origin, refs |-> refs, at |-> now, openEnded |-> openEnded]
Snapshot(ps) == [at |-> now, periods |-> ps]

Observe(actor, expected, observedAt, refs) ==
    /\ Principal(actor) = Owner /\ enabled /\ head = 0 /\ expected = 0
    /\ now = 4 /\ observedAt \in 1..now
    /\ EvidenceOK(refs) \/ Fault = "accept-revoked-observation"
    /\ observation' = [owner |-> Owner, observed |-> observedAt, at |-> now]
    /\ head' = 1
    /\ facts' = <<Fact("observed", "PENDING", IF actor = Owner THEN "direct" ELSE "delegated", refs, TRUE)>>
    /\ history' = <<Snapshot({Period(observedAt, OpenEnd, 1)})>>
    /\ UNCHANGED <<now, tombstone, ann, lease, draft, enabled, sources, destination, approval>>

Replace(ps, lo, hi, id) ==
    LET touched == {p \in ps : Overlaps(p,lo,hi)}
        left == {Period(p.lo, lo, p.fact) : p \in {q \in touched : q.lo < lo}}
        right == {Period(hi, p.hi, p.fact) : p \in {q \in touched : hi < q.hi}}
    IN (ps \ touched) \cup left \cup right \cup {Period(lo,hi,id)}

(* Representative requests: first confirm the open observation, then correct
   [2,4). A correction intersects real stored periods; none are edited in place. *)
Correct(actor, expected, lo, hi, text, added) ==
    /\ head \in 1..3 /\ expected = head /\ actor = observation.owner
    /\ enabled /\ ~tombstone /\ Retained /\ now > history[head].at
    /\ lo \in observation.observed..(OpenEnd-1) /\ hi \in (lo+1)..OpenEnd
    /\ LET touched == {p \in Current : Overlaps(p,lo,hi)}
           oldRefs == UNION {facts[p.fact].refs : p \in touched}
           origin == IF \A p \in touched : facts[p.fact].origin = "direct"
                     THEN "direct" ELSE "non-direct"
           refs == IF Fault = "drop-inherited-sources" THEN added ELSE oldRefs \cup added
           periods == IF Fault = "overwrite-timeline" THEN {Period(lo,hi,head+1)}
                      ELSE Replace(Current,lo,hi,head+1)
       IN /\ touched # {} /\ EvidenceOK(oldRefs \cup added)
          /\ head' = head + 1
          /\ facts' = Append(facts, Fact(text, "ACTIVE", origin, refs, hi = OpenEnd))
          /\ history' = Append(history,Snapshot(periods))
    /\ UNCHANGED <<now, observation, tombstone, ann, lease, draft, enabled, sources, destination, approval>>

(* A pending observation can be leased in the consolidation schedule, where
   that capability is enabled. Results distinguish conflict, below threshold and high confidence.
   The same lease remains in a worker's hands after correction or Forget. *)
LeaseConsolidation ==
    /\ Scenario = "consolidation" /\ head = 1 /\ ~tombstone /\ enabled /\ Retained
    /\ lease = Idle /\ EvidenceOK(facts[1].refs)
    /\ lease' = [owner |-> observation.owner, input |-> head]
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann,
                   draft, enabled, sources, destination, approval>>

Consolidate(outcome) ==
    /\ lease \notin {Idle, Done} /\ Len(history) > 0
    /\ now > history[Len(history)].at
    /\ \/ /\ ~tombstone /\ enabled /\ Retained /\ head = lease.input
          /\ observation.owner = lease.owner /\ EvidenceOK(facts[lease.input].refs)
       \/ Fault = "late-consolidation" /\ tombstone
    /\ IF outcome = "low"
       THEN UNCHANGED <<head, history, facts>>
       ELSE LET state == IF outcome = "conflict" THEN "DISPUTED" ELSE "ACTIVE"
                id == Len(facts) + 1
            IN /\ head' = head + 1
               /\ facts' = Append(facts,Fact("derived",state,"derived",facts[1].refs,TRUE))
               /\ history' = Append(history,Snapshot({Period(observation.observed,OpenEnd,id)}))
    /\ lease' = Done
    /\ UNCHANGED <<now, observation, tombstone, ann, draft, enabled, sources, destination, approval>>

(* `ann` is a cache of candidate fact IDs, not an authority. Physical binding
   and delayed encoder writes are modeled in MemoryIndex. *)
IndexFact ==
    /\ head > 0 /\ enabled /\ ~tombstone /\ Retained
    /\ \E p \in Current :
          /\ facts[p.fact].status = "ACTIVE" /\ EvidenceOK(facts[p.fact].refs)
          /\ p.fact \notin ann /\ ann' = ann \cup {p.fact}
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone,
                   lease, draft, enabled, sources, destination, approval>>

KnowledgeAt(knownAt) ==
    LET past == {i \in DOMAIN history : history[i].at <= knownAt}
    IN IF past = {} THEN None ELSE CHOOSE i \in past : \A j \in past : j <= i

(* Splitting a validity period copies the fact reference, not its review policy. *)
ReviewAt(p) == LET f == facts[p.fact]
    IN IF f.status = "ACTIVE" /\ (IF Fault = "review-from-slice" THEN p.hi = OpenEnd ELSE f.openEnded)
       THEN f.at + ReviewDays ELSE 0
StateOf(p) == LET due == ReviewAt(p) IN
    IF due # 0 /\ now >= due THEN "STALE" ELSE facts[p.fact].status

GetMemory(actor, validAt, knownAt) ==
    IF observation = None THEN None
    ELSE IF Principal(actor) # observation.owner \/ ~enabled \/ ~Retained
         \/ (tombstone /\ Fault # "historical-forget-bypass")
    THEN None
    ELSE LET i == KnowledgeAt(IF knownAt = 0 THEN now ELSE knownAt)
         IN IF i = None THEN None
            ELSE LET p == Slice(history[i].periods,IF validAt = 0 THEN now ELSE validAt)
                 IN IF p = None THEN None
                    ELSE IF ~EvidenceOK(facts[p.fact].refs) THEN None
                    ELSE [version |-> head, factVersion |-> p.fact, text |-> facts[p.fact].text,
                          state |-> StateOf(p), validFrom |-> p.lo,
                          validTo |-> IF p.hi = OpenEnd THEN 0 ELSE p.hi,
                          recordedAt |-> history[i].at,
                          recordedUntil |-> IF i < Len(history) THEN history[i+1].at ELSE 0,
                          reviewAt |-> ReviewAt(p)]

ListMemories(actor, filter) ==
    LET m == GetMemory(actor,now,now)
    IN IF m = None THEN {} ELSE IF filter \in {"all", m.state} THEN {m} ELSE {}

Recall(actor, validAt, knownAt, useANN) ==
    LET m == GetMemory(actor,validAt,knownAt)
    IN IF m = None THEN {}
       ELSE IF m.state = "ACTIVE" /\ (~useANN \/ m.factVersion \in ann) THEN {m} ELSE {}

Forget(actor, expected) ==
    /\ head > 0 /\ ~tombstone /\ actor = observation.owner /\ expected = head
    /\ tombstone' = TRUE /\ head' = head + 1 /\ approval' = None
    /\ UNCHANGED <<now, observation, history, facts, ann, lease, draft,
                   enabled, sources, destination>>

ForgetExpired ==
    /\ observation # None /\ ~Retained
    /\ Forget(observation.owner,head)

Purge ==
    /\ tombstone /\ Len(history) > 0
    /\ history' = <<>> /\ facts' = <<>> /\ ann' = {}
    /\ UNCHANGED <<now, observation, head, tombstone, lease, draft, enabled, sources, destination, approval>>

(* Actor identifies trusted interaction mode, not a client-supplied owner ID.
   destination uses trusted resolved state, not a submitted KB or collection ID. *)
Confirmation(actor, expected, seenHead, seenFact, text, confirmed) ==
    [actor |-> actor, expected |-> expected, head |-> seenHead, fact |-> seenFact,
     text |-> text, confirmed |-> confirmed, target |-> "team/collection"]

PrepareProposal ==
    /\ approval = None /\ draft = None
    /\ LET m == GetMemory(Owner,now,now)
       IN IF m = None THEN FALSE
          ELSE /\ m.state = "ACTIVE"
               /\ LET exact == Confirmation(Owner,0,head,m.factVersion,m.text,TRUE)
                      alternatives == {Confirmation("owner-agent",0,head,m.factVersion,m.text,TRUE),
                                       Confirmation(Owner,0,head,m.factVersion,"other text",TRUE),
                                       Confirmation(Owner,0,head,0,m.text,TRUE),
                                       Confirmation(Owner,1,head,m.factVersion,m.text,TRUE),
                                       Confirmation(Owner,0,head,m.factVersion,m.text,FALSE)}
                  IN approval' \in (IF Scenario = "timeline" THEN {exact} \cup alternatives ELSE {exact})
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann, lease,
                   draft, enabled, sources, destination>>

ProposeKnowledge ==
    /\ approval # None /\ draft = None /\ approval.expected = 0 /\ approval.confirmed
    /\ approval.actor = Owner \/ (Fault = "copy-agent" /\ approval.actor = "owner-agent")
    /\ destination = "writable" /\ ~tombstone
    /\ LET m == GetMemory(approval.actor,now,now)
       IN IF m = None THEN FALSE
          ELSE /\ m.state = "ACTIVE"
               /\ approval.head = head \/ Fault = "copy-stale-confirmation"
               /\ <<approval.fact, approval.text>> = <<m.factVersion, m.text>>
               /\ facts[m.factVersion].origin = "direct" \/ Fault = "copy-derived"
               /\ facts[m.factVersion].refs = {} \/ Fault = "copy-dependent"
               /\ draft' = [id |-> "team-doc", revision |-> 1, published |-> FALSE,
                            target |-> approval.target, text |-> approval.text]
    /\ approval' = None
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann,
                   lease, enabled, sources, destination>>

DiscardProposal ==
    /\ approval # None /\ approval' = None
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann, lease,
                   draft, enabled, sources, destination>>

Tick == /\ now < ClockBound /\ now' = now + 1 /\ UNCHANGED <<observation, head,
           history, facts, tombstone, ann, lease, draft, enabled, sources, destination, approval>>
Disable == /\ Scenario = "timeline" /\ enabled /\ enabled' = FALSE
           /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann,
                          lease, draft, sources, destination, approval>>
RevokeEvidence ==
    /\ Scenario = "sources" /\ ~tombstone
    /\ \E e \in sources : sources' = sources \ {e}
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann, lease,
                   draft, enabled, destination, approval>>
RestrictTarget ==
    /\ Scenario = "timeline" /\ destination = "writable" /\ approval # None /\ head = 2
    /\ approval = Confirmation(Owner,0,2,2,"first",TRUE)
    /\ destination' \in {"write-denied", "memory-disabled", "archived"}
    /\ UNCHANGED <<now, observation, head, history, facts, tombstone, ann, lease,
                   draft, enabled, sources, approval>>

Next ==
    \/ \E a \in IF Scenario = "consolidation" THEN Actors ELSE {Owner, "other"}, e \in 0..1 :
          Observe(a,e,1,InitialEvidence)
    \/ \E a \in Actors, e \in 1..3 : /\ Len(history) > 0
          /\ IF Len(history) = 1 \/ facts[Len(facts)].text = "derived"
             THEN Correct(a,e,observation.observed,OpenEnd,"first",{})
             ELSE IF Scenario \in {"timeline", "sources"} /\ facts[Len(facts)].text = "first"
                  THEN Correct(a,e,2,4,"second",AddedEvidence) ELSE FALSE
    \/ LeaseConsolidation
    \/ \E outcome \in {"low", "high", "conflict"} : Consolidate(outcome)
    \/ \E a \in Actors, e \in 1..4 : Forget(a,e)
    \/ ForgetExpired \/ Purge \/ IndexFact
    \/ (Scenario # "retention" /\ (PrepareProposal \/ ProposeKnowledge \/ DiscardProposal))
    \/ Tick \/ Disable \/ RevokeEvidence \/ RestrictTarget
Spec == Init /\ [][Next]_v

WellFormed ==
    /\ now \in 4..ClockBound /\ head \in 0..5
    /\ Len(facts) = Len(history) /\ (observation = None) = (head = 0)
    /\ ~tombstone => head = Len(history)
    /\ ann \subseteq DOMAIN facts
    /\ \A i \in DOMAIN history :
          /\ history[i].at <= now /\ (i > 1 => history[i-1].at < history[i].at)
          /\ \A p \in history[i].periods :
                /\ observation.observed <= p.lo /\ p.lo < p.hi /\ p.hi <= OpenEnd
                /\ p.fact \in 1..i
                /\ \A q \in history[i].periods \ {p} : ~Overlaps(q,p.lo,p.hi)

SourcesValidAtObserve ==
    [][(head = 0 /\ head' > 0) =>
        /\ observation'.owner = Owner /\ observation'.at = now
        /\ observation'.observed <= now /\ facts'[1].refs \subseteq sources]_v

(* The schedule's patch is an independent input; compare each business-time
   point against the precommit timeline, not to a second execution of Replace. *)
IsCorrection == Len(facts') > Len(facts) /\ facts'[Len(facts')].text \in {"first", "second"}
CorrectionContract ==
    [][IsCorrection =>
       LET latest == facts'[Len(facts')]
           lo == IF latest.text = "first" THEN observation.observed ELSE 2
           hi == IF latest.text = "first" THEN OpenEnd ELSE 4
           added == IF latest.text = "first" THEN {} ELSE AddedEvidence
       IN /\ SubSeq(history',1,Len(history)) = history
          /\ SubSeq(facts',1,Len(facts)) = facts
          /\ \A t \in observation.observed..(OpenEnd-1) :
                LET old == Slice(Current,t)
                    new == Slice(history'[Len(history')].periods,t)
                IN IF lo <= t /\ t < hi
                   THEN IF new = None THEN FALSE ELSE new.fact = head' /\ latest.status = "ACTIVE"
                   ELSE IF old = None THEN new = None
                        ELSE IF new = None THEN FALSE ELSE old.fact = new.fact
          /\ latest.openEnded = (hi = OpenEnd)
          /\ latest.refs = added \cup UNION {facts[p.fact].refs : p \in {q \in Current : Overlaps(q,lo,hi)}}]_v

ValidTimes == 0..(OpenEnd-1)
KnownTimes == 0..now
ForgetBlocksHistory ==
    tombstone =>
       /\ ListMemories(Owner,"all") = {}
       /\ \A k \in KnownTimes, t \in ValidTimes :
              /\ GetMemory(Owner,t,k) = None
              /\ Recall(Owner,t,k,FALSE) = {} /\ Recall(Owner,t,k,TRUE) = {}

NoLateMemoryWrite ==
    [][tombstone => /\ tombstone' /\ head' = head /\ ann' \subseteq ann
                    /\ Len(history') <= Len(history)]_v

(* Audit the actual projections (including the intended empty results) against
   the stored timelines, trusted owner, source policy and recorded-time expiry. *)
ReadContract ==
    /\ ListMemories("other","all") = {}
    /\ \A a \in Actors, filter \in {"all", "ACTIVE", "PENDING", "STALE", "DISPUTED"} :
           LET current == GetMemory(a,0,0)
           IN ListMemories(a,filter) =
                (IF current = None THEN {} ELSE IF filter \in {"all",current.state} THEN {current} ELSE {})
    /\ \A k \in KnownTimes, t \in ValidTimes :
          /\ GetMemory("other",t,k) = None /\ Recall("other",t,k,TRUE) = {}
          /\ LET m == GetMemory(Owner,t,k)
                 i == KnowledgeAt(IF k = 0 THEN now ELSE k)
                 p == IF i = None THEN None ELSE Slice(history[i].periods,IF t = 0 THEN now ELSE t)
             IN IF p = None \/ tombstone \/ ~enabled \/ ~RecordedRetention
                THEN m = None
                ELSE LET f == facts[p.fact]
                     IN IF ~(f.refs \subseteq sources) THEN m = None
                        ELSE /\ m # None
                             /\ <<m.version, m.factVersion, m.text>> = <<head, p.fact, f.text>>
                             /\ m.reviewAt = (IF f.status = "ACTIVE" /\ f.openEnded THEN f.at + ReviewDays ELSE 0)
                             /\ m.state = (IF f.status = "ACTIVE" /\ f.openEnded /\
                                              f.at + ReviewDays <= now THEN "STALE" ELSE f.status)
                             /\ Recall(Owner,t,k,FALSE) = (IF m.state = "ACTIVE" THEN {m} ELSE {})
                             /\ Recall(Owner,t,k,TRUE) =
                                   (IF m.state = "ACTIVE" /\ p.fact \in ann THEN {m} ELSE {})

(* Audit copy against the precommit fact and captured preview. The independent
   document itself has no private revision pointer or dependency list. *)
IndependentDraft ==
    [][ /\ (draft # None => draft' = draft)
       /\ (draft # draft' /\ draft' # None =>
           LET p == Slice(Current,now)
           IN /\ p # None /\ approval # None
              /\ facts[p.fact].origin = "direct" /\ facts[p.fact].refs = {}
              /\ facts[p.fact].status = "ACTIVE"
              /\ ~facts[p.fact].openEnded \/ now < facts[p.fact].at + ReviewDays
              /\ approval.actor = observation.owner /\ approval.expected = 0 /\ approval.confirmed
              /\ <<approval.head, approval.fact, approval.text>> = <<head, p.fact, facts[p.fact].text>>
              /\ draft'.text = facts[p.fact].text /\ ~draft'.published
              /\ draft'.target = approval.target
              /\ destination = "writable" /\ enabled /\ ~tombstone /\ RecordedRetention) ]_v

NoCorrectedHistory ==
    [](~( LET before == GetMemory(Owner,2,5)
              within == GetMemory(Owner,2,6)
              left == GetMemory(Owner,1,6)
              right == GetMemory(Owner,4,6)
          IN /\ head = 3 /\ \A m \in {before,within,left,right} : m # None
             /\ before.text = "first" /\ before.recordedUntil = 6
             /\ within.text = "second" /\ within.factVersion = 3
             /\ left.text = "first" /\ right.text = "first"
             /\ right.version = 3 /\ right.factVersion = 2
             /\ now = 6 /\ ListMemories(Owner,"ACTIVE") = {GetMemory(Owner,6,6)} ))
NoIndependentForgottenCopy ==
    [](~( /\ tombstone /\ enabled /\ 2 \in ann /\ draft # None /\ draft.text = "first"
          /\ history # <<>> /\ head = 4 /\ GetMemory(Owner,2,5) = None
          /\ Recall(Owner,2,5,TRUE) = {} ))
NoDisabledForget == [][~(head > 0 /\ ~enabled /\ ~tombstone /\ tombstone')]_v
NoSplitReviewDeadline == [](~(now = 7 /\ head = 3 /\ enabled /\ ~tombstone /\ 2 \in ann /\ history[3].at = 6
    /\ LET original == GetMemory(Owner,1,5)
           split == GetMemory(Owner,1,6)
           corrected == GetMemory(Owner,2,6)
       IN /\ original.factVersion = 2 /\ split.factVersion = 2 /\ split.validTo = 2
          /\ original.state = "STALE" /\ split.state = "STALE" /\ original.reviewAt = 7 /\ split.reviewAt = 7
          /\ Recall(Owner,1,6,FALSE) = {} /\ Recall(Owner,1,6,TRUE) = {}
          /\ corrected.factVersion = 3 /\ corrected.state = "ACTIVE" /\ corrected.reviewAt = 0))
NoBackdatedStale ==
    [](~( /\ now = 7 /\ head = 2 /\ observation.observed = 1 /\ observation.at = 4
          /\ GetMemory(Owner,7,7) # None /\ GetMemory(Owner,7,7).state = "STALE"
          /\ Recall(Owner,5,5,FALSE) = {} ))
NoRecordedExpiry ==
    [][~( /\ ForgetExpired /\ now = observation.at + RetentionDays /\ ann # {}
          /\ GetMemory(Owner,5,5) = None /\ tombstone' )]_v
NoDispute == [](~( /\ GetMemory(Owner,now,now) # None
                   /\ GetMemory(Owner,now,now).state = "DISPUTED"
                   /\ Recall(Owner,now,now,FALSE) = {} ))
NoRevokedMemorySource ==
    [](~( /\ head = 3 /\ Len(history) = 3 /\ ~tombstone /\ enabled /\ ann # {}
          /\ sources = {"policy@2"} /\ GetMemory(Owner,2,6) = None ))
=============================================================================
