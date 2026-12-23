------------------------------ MODULE Search -------------------------------
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"hybrid", "degrade", "memo", "chunks", "online", "scope", "egress"}
ASSUME Fault \in {"none", "unfiltered-model", "raw-rank", "filter-after-score", "partial-without-consent",
                 "empty-on-limit", "mixed-window", "ignore-authority", "old-plan", "fallback-consent",
                 "fallback-terminal", "memo-key", "memo-no-recheck", "cursor-generation",
                 "hot-memo", "hot-limit", "stale-encoding", "scope-bypass", "role-expansion",
                 "filter-doc", "filter-collection", "filter-tags", "filter-from", "filter-until",
                 "read-as-egress", "egress-policy-bypass", "snippet-split", "evidence-truncate", "evidence-stale",
                 "evidence-invalid", "missing-index-admitted"}

P == INSTANCE ReadPaging
S == INSTANCE SearchSource

(* Bound: one request (one optional memo lookup/restart or linked chunk/evidence
   sequence), one world change, at most two candidate rounds, three lanes, eight
   unique accepted IDs and six ticks per request. Backend IDs can mention
   stale or wrong-KB rows. Trusted adapters supply actual parents, frozen text,
   complete dependency ledgers, current proof decisions, opaque fingerprints and
   incremental paging sizes. Encoding binds symbolic artifacts, not vector values.
   No fairness, real elapsed time, backend recall or model quality claim. *)
Lanes == <<"bm25", "dense", "sparse">>
Channels == {Lanes[i] : i \in DOMAIN Lanes}
Docs == {"a", "b", "c", "denied", "input", "outside", "foreign", "no-doc", "no-collection",
         "no-tags", "before", "until", "long"}
Kb(doc) == IF doc = "foreign" THEN "annex" ELSE "library"
Row(doc, gen, release, space, ord) ==
    [doc |-> doc, rev |-> 1, gen |-> gen, release |-> release, space |-> space, ord |-> ord]
Rows == <<Row("a", 1, 1, 1, 0),       \* old physical release
          Row("denied", 2, 2, 2, 0),  \* readable anchor, unreadable input
          Row("outside", 2, 2, 2, 0),
          Row("a", 2, 2, 2, 0), Row("b", 2, 2, 2, 0), Row("c", 2, 2, 2, 0), Row("a", 2, 2, 2, 1),
          Row("a", 2, 2, 1, 0),      \* incompatible space, same release/generation
          Row("a", 3, 2, 2, 0), Row("a", 3, 2, 2, 1),
          Row("a", 2, 3, 3, 0),      \* rebuilt release, same vector width
          Row("foreign", 2, 2, 2, 0), Row("no-doc", 2, 2, 2, 0), Row("no-collection", 2, 2, 2, 0),
          Row("no-tags", 2, 2, 2, 0), Row("before", 2, 2, 2, 0), Row("until", 2, 2, 2, 0)>>
Ids == DOMAIN Rows
Revision(doc, rev) == [kb |-> Kb(doc), doc |-> doc, rev |-> rev]
DocSources(ref) == {ref} \cup (CASE ref.doc = "denied" -> {Revision("input", 1)}
                                 [] ref.doc = "b" -> {Revision("c", 1)}
                                 [] OTHER -> {})
Actual(id) == DocSources(Revision(Rows[id].doc, Rows[id].rev))
Collection(doc) == CASE doc \in {"outside", "no-collection"} -> "external"
                       [] doc \in {"b", "c"} -> "handbook"
                       [] OTHER -> "manuals"
Tags(doc) == IF doc \in {"outside", "no-tags"} THEN {"review"} ELSE {"review", "policy"}
PublishedTime(doc) == CASE doc \in {"outside", "until"} -> 20
                          [] doc = "before" -> 9
                          [] doc = "b" -> 19
                          [] OTHER -> 10
Primary(q, k, allow) ==
    [caller |-> "alice", delegation |-> "interactive", purpose |-> "look-up", kb |-> "library",
     query |-> q, filter |-> [docs |-> {}, collections |-> {"manuals", "handbook"},
         tags |-> {"review", "policy"}, from |-> 10, until |-> 20],
     k |-> k, allow |-> allow, selected |-> Channels, noRerank |-> FALSE, timeout |-> 0]
ChunkContext == [Primary("a/chunks", 1, FALSE) EXCEPT !.purpose = "ListChunks"]
SearchContext == Primary("review", 3, FALSE)
Contexts(c) == {c, [c EXCEPT !.caller = "bob"], [c EXCEPT !.delegation = "agent"],
                  [c EXCEPT !.purpose = "different"], [c EXCEPT !.query = "other"],
                  [c EXCEPT !.filter.docs = {"b"}], [c EXCEPT !.k = 2], [c EXCEPT !.kb = "annex"]}

VARIABLES phase, world, req, pinned, scan, modelInput, modelOutput, result, memo, cursor
vars == <<phase, world, req, pinned, scan, modelInput, modelOutput, result, memo, cursor>>

Published(d) == CASE world = "withdraw" /\ d = "c" -> 0
                     [] world = "replace" /\ d = "a" -> 2
                     [] OTHER -> 1
ActiveGen(d) == IF world = "rotate-generation" /\ d = "a" THEN 3 ELSE 2
Rebuild == world \in {"cutover", "sparse-cutover"}
Release == CASE Rebuild -> 3 [] world = "no-index" -> 0 [] OTHER -> 2
Config == CASE world = "hot" -> 3 [] Rebuild -> 4 [] OTHER -> 2
Space == IF Rebuild THEN 3 ELSE 2
Encoding(dense, vocabulary, pin) == [dim |-> 4, dense |-> dense, vocabulary |-> vocabulary, pin |-> pin]
CurrentEncoding == Encoding(IF world = "cutover" THEN 3 ELSE 2,
                            IF world = "sparse-cutover" THEN 3 ELSE 2,
                            IF world = "pin-change" THEN 3 ELSE 2)
NoEncoding == Encoding(0, 0, 0)
InitialEncoding == Encoding(2, 2, 2)
Epoch == IF world \in {"revoke", "gate-closed"} THEN 2 ELSE 1
Content == IF world \in {"replace", "withdraw"} THEN 2 ELSE 1
Watermarks == [config |-> Config, release |-> Release, encoding |-> CurrentEncoding,
               epoch |-> Epoch, content |-> Content]
Authority == world \notin {"unknown", "gate-closed"}
ModelEnabled == world # "model-disabled"
EgressProofKnown == world # "egress-unknown"
SnapshotLive == world # "expired"

(* Grants are trusted adapter facts. The KB manager role inherits down actual
   parents, not a caller-supplied KB. Dana has only direct document grants; the
   manager of Annex has no Library read or model permission. Denials prevail. *)
ParentRole(c, kb) == CASE c.caller \in {"alice", "bob"} -> "viewer"
                         [] c.caller = "manager" /\ kb = "annex" -> "manager"
                         [] OTHER -> "none"
ParentDenied(c, d) == c.caller = "dana" /\ Collection(d) = "external"
DirectRead(c, d) == c.caller = "dana" /\ d \in {"a", "no-collection"}
ReadGranted(c, d) == /\ d # "input" /\ ~ParentDenied(c, d)
    /\ ~(world = "revoke" /\ d = "c" /\ c.caller = "alice")
    /\ (ParentRole(c, Kb(d)) # "none" \/ DirectRead(c, d))
CanRead(c, d) == ReadGranted(c, d) \/ (Fault = "role-expansion" /\ c.caller \in {"manager", "dana"})
RefCurrent(ref) == ref.kb = Kb(ref.doc) /\ Published(ref.doc) = ref.rev
CanReadRef(c, ref) == Authority /\ \A s \in DocSources(ref) : RefCurrent(s) /\ CanRead(c, s.doc)
SendToModel(c, ref, purpose) ==
    /\ ReadGranted(c, ref.doc) /\ RefCurrent(ref)
    /\ ~(purpose = "rerank" /\ Scenario = "egress" /\ ref.doc = "c")
    /\ ~(purpose = "rerank" /\ world = "egress-closed" /\ ref.doc = "a")
Manifest(id) == IF world = "manifest-lost" /\ id \in {4, 5, 6, 7, 9, 10}
                THEN {} ELSE Actual(id)
Complete(id) == Manifest(id) = Actual(id)
Matches(c, d) == LET f == c.filter IN
    /\ (Fault = "filter-doc" \/ f.docs = {} \/ d \in f.docs)
    /\ (Fault = "filter-collection" \/ f.collections = {} \/ Collection(d) \in f.collections)
    /\ (Fault = "filter-tags" \/ f.tags \subseteq Tags(d))
    /\ (Fault = "filter-from" \/ f.from = 0 \/ f.from <= PublishedTime(d))
    /\ (Fault = "filter-until" \/ f.until = 0 \/ PublishedTime(d) < f.until)
Current(id) == LET row == Rows[id] IN
    /\ row.rev = Published(row.doc) /\ row.gen = ActiveGen(row.doc)
    /\ row.release = Release /\ row.space = Space
SourcesLive(c, id) == \A ref \in Actual(id) : RefCurrent(ref) /\ CanRead(c, ref.doc)
Eligible(c, id) == Current(id) /\ Matches(c, Rows[id].doc) /\
    (Fault = "scope-bypass" \/ c.kb = Kb(Rows[id].doc))
SafeHit(c, id) == Authority /\ Eligible(c, id) /\ Complete(id) /\ SourcesLive(c, id)

Items(s) == {s[i] : i \in DOMAIN s}
Min(a, b) == IF a < b THEN a ELSE b
Prefix(s, k) == SubSeq(s, 1, Min(Len(s), k))
Before(s, i) == SubSeq(s, 1, i - 1)
(* Select by position, not value, since lanes can contain duplicates. *)
RECURSIVE SelectSeqIndices(_, _)
SelectSeqIndices(s, positions) ==
    IF Len(s) = 0 THEN <<>> ELSE
      (IF 1 \in positions THEN <<s[1]>> ELSE <<>>) \o
      SelectSeqIndices(Tail(s), {i - 1 : i \in positions \ {1}})
Unique(s) == SelectSeqIndices(s, {i \in DOMAIN s : s[i] \notin Items(Before(s, i))})

Raw(q, lane, n) ==
    CASE q = "review" ->
           IF n = 1 THEN CASE lane = "bm25" -> <<1, 2, 8, 4, 4, 7>>
                              [] lane = "dense" -> <<4, 5>>
                              [] OTHER -> <<3, 4, 5>>
           ELSE CASE lane = "bm25" -> <<5, 6>>
                     [] lane = "dense" -> <<6, 7>>
                     [] OTHER -> <<6>>
      [] q = "limited" -> IF n = 1 THEN <<1, 2, 3>> ELSE <<4>>
      [] q = "round-limit" -> IF n = 1 THEN <<1>> ELSE <<4>>
      [] q = "empty" -> <<1, 2>>
      [] q = "scope" -> <<4, 5, 12, 13, 14, 15, 16, 17>>
      [] q = "online" -> <<4, 5, 11>>
      [] OTHER -> IF lane = "bm25" THEN <<4>> ELSE <<5>>
StreamRounds(q) == IF q \in {"review", "limited", "round-limit"} THEN 2 ELSE 1
EnabledChannels == IF Scenario = "degrade" THEN {"bm25", "dense"} ELSE Channels
Successful(r) == CASE r.query = "channel" -> {"bm25"}
                      [] r.query = "all-down" -> {}
                      [] OTHER -> r.selected
RoundCap == IF Scenario = "degrade" THEN 1 ELSE 2
CandidateCap == IF Scenario = "degrade" THEN 2 ELSE 8
Deadline(r) == IF r.timeout = 0 THEN 6 ELSE r.timeout
PlanK(r) == IF r.k # 0 THEN r.k ELSE IF Config = 3 /\ Fault # "hot-limit" THEN 2 ELSE 1
VectorLanes == {"dense", "sparse"}
WantsVector(c) == c.selected \cap VectorLanes # {}
WindowSize == 2
MaxHitsPerDoc == 1
SnippetBudget == 8
PlanValid(r, cfgAllow) == /\ Authority
    /\ r.kb \in {"library", "annex"}
    /\ r.selected # {} /\ r.selected \subseteq EnabledChannels
    /\ r.k \in 0..3 /\ r.timeout \in 0..6 /\ r.query # ""
    /\ (r.filter.until = 0 \/ r.filter.from < r.filter.until)
    /\ (~r.allow \/ cfgAllow)

BlankScan == [round |-> 0, ids |-> {}, rows |-> [l \in Channels |-> <<>>],
              executed |-> {}, capped |-> FALSE, clock |-> 0, stageEnd |-> 0, artifact |-> NoEncoding]
ScanRound == LET n == scan.round + 1
                 lanes == Successful(req.context)
                 batch == [l \in Channels |-> IF l \in lanes THEN Raw(req.context.query, l, n) ELSE <<>>]
                 add == SelectSeq(Unique(batch[Lanes[1]] \o batch[Lanes[2]] \o batch[Lanes[3]]),
                                  LAMBDA id : id \notin scan.ids)
                 accepted == scan.ids \cup Items(Prefix(add, CandidateCap - Cardinality(scan.ids)))
             IN [scan EXCEPT !.round = n, !.ids = accepted, !.executed = lanes,
                 !.rows = [l \in Channels |-> scan.rows[l] \o SelectSeq(batch[l], LAMBDA id : id \in accepted)],
                 !.capped = Cardinality(accepted) < Cardinality(scan.ids) + Len(add),
                 !.clock = @ + 1]
LaneForRanking(l) == SelectSeq(Unique(scan.rows[l]), LAMBDA id :
    SafeHit(req.context, id) \/ (Fault = "filter-after-score" /\ id \in {2, 3, 8}))
ScoringIds == {id \in UNION {Items(LaneForRanking(l)) : l \in Channels} : SafeHit(req.context, id)}
LaneRank(l, id) ==
    LET eligible == LaneForRanking(l)
        rows == IF Fault = "raw-rank" THEN scan.rows[l] ELSE eligible IN
    IF id \in Items(eligible) THEN CHOOSE i \in DOMAIN rows : rows[i] = id /\ id \notin Items(Before(rows, i))
    ELSE 0
(* Exact integer scaling: only four visible unique rows in any fixture lane.
   61*62*63*64 is a common denominator for 1/(60+rank). *)
RrfScale == 61 * 62 * 63 * 64
Weight(l) == 1
Contribution(l, r) == IF r = 0 THEN 0 ELSE Weight(l) * (RrfScale \div (60 + r))
Score(id) == Contribution("bm25", LaneRank("bm25", id)) +
             Contribution("dense", LaneRank("dense", id)) +
             Contribution("sparse", LaneRank("sparse", id))
DocKey(id) == CASE Rows[id].doc = "a" -> 1 [] Rows[id].doc = "b" -> 2 [] Rows[id].doc = "c" -> 3
                   [] OTHER -> id + 3
FusedBefore(a, b) == Score(a) > Score(b) \/
    (Score(a) = Score(b) /\ (DocKey(a) < DocKey(b) \/ (DocKey(a) = DocKey(b) /\ a < b)))
RECURSIVE SortIds(_, _)
SortIds(ids, before) == IF ids = {} THEN <<>> ELSE
    LET a == CHOOSE id \in ids : \A b \in ids \ {id} : before[id][b] IN
        <<a>> \o SortIds(ids \ {a}, before)
Fused == SortIds(ScoringIds, [a \in ScoringIds |-> [b \in ScoringIds |-> FusedBefore(a, b)]])
OutputOrder(order) ==
    Prefix(SelectSeqIndices(order, {i \in DOMAIN order :
        Cardinality({j \in 1..(i - 1) : Rows[order[j]].doc = Rows[order[i]].doc}) < MaxHitsPerDoc}), req.k)
StillMore == scan.round < StreamRounds(req.context.query) /\ scan.executed # {}
Enough == Cardinality({Rows[id].doc : id \in ScoringIds}) >= req.k
Limited == Fault # "empty-on-limit" /\ ~Enough /\
    (scan.capped \/ (StillMore /\ (scan.round = RoundCap \/ Cardinality(scan.ids) = CandidateCap)))
BackendEnded == ~StillMore /\ ~scan.capped
FailedLane == req.context.selected # scan.executed
Reasons == (IF Limited THEN {"CANDIDATE_LIMIT"} ELSE {}) \cup
           (IF FailedLane THEN {"CHANNEL_UNAVAILABLE"} ELSE {})
Consent == req.configAllow /\ req.context.allow /\ scan.executed # {}
CanDeliverBudget == Reasons = {} \/ Consent \/ Fault = "partial-without-consent"
CanStopScan == Enough \/ BackendEnded \/ scan.capped \/ scan.round = RoundCap \/ Cardinality(scan.ids) = CandidateCap
ConsistentScan == \A id \in scan.ids : Eligible(req.context, id) => Complete(id)
CurrentPlan == pinned = Watermarks
HasTime == scan.clock < Deadline(req.context)
GuardedScan == Authority /\ HasTime /\ CurrentPlan /\ ConsistentScan

MayRerank(id) == \A ref \in Actual(id) : SendToModel(req.context, ref, "rerank")
RerankWindow == Prefix(SelectSeq(Fused, LAMBDA id : MayRerank(id) \/ Fault = "read-as-egress"), WindowSize)
ModelPolicyCurrent == ModelEnabled /\ EgressProofKnown /\ \A id \in Items(modelInput) : MayRerank(id)
ModelScore(id) == IF id = 5 THEN 2 ELSE 1
ModelOrder == LET ids == Items(modelInput) IN SortIds(ids, [a \in ids |->
    [b \in ids |-> ModelScore(a) > ModelScore(b) \/
        (ModelScore(a) = ModelScore(b) /\ FusedBefore(a, b))]])
ApplyWindow(order) == order \o SelectSeq(Fused, LAMBDA id : id \notin Items(modelInput))

Reply(code) == [code |-> code, hits |-> <<>>, executed |-> {}, config |-> 0,
                partial |-> FALSE, reranked |-> FALSE, warnings |-> {}, chunks |-> <<>>, nextPage |-> FALSE,
                evidence |-> "none"]
RowRef(id) == Revision(Rows[id].doc, Rows[id].rev)
RowSpan(id) == IF Rows[id].ord = 0 THEN <<0, 10>> ELSE <<10, 11>>
SnippetSpan(id) == IF Fault = "snippet-split" /\ Rows[id].ord = 0 THEN <<0, SnippetBudget>>
                   ELSE S!Narrow(RowRef(id), RowSpan(id), SnippetBudget)
Hit(id, rank) == [id |-> id, rank |-> rank, fused |-> Score(id),
                 lanes |-> [l \in Channels |-> LaneRank(l, id)],
                 snippet |-> S!ReadSpan(RowRef(id), SnippetSpan(id))]
SearchReply(order, reranked, extra) == LET hits == OutputOrder(order) IN
    [Reply("OK") EXCEPT !.hits = [i \in DOMAIN hits |-> Hit(hits[i], i)],
         !.executed = scan.executed, !.config = pinned.config, !.partial = (Reasons \cup extra) # {},
         !.reranked = reranked, !.warnings = Reasons \cup extra]
BlankMemo == [context |-> SearchContext, marks |-> "none", reply |-> Reply("Pending")]
BlankCursor == P!PageCursor("none", 0, 0)
Request(c, cfgAllow, fallback) == [context |-> c, k |-> PlanK(c), configAllow |-> cfgAllow,
                                  fallback |-> fallback, snippets |-> <<>>, evidenceRequests |-> {}]

Init == /\ phase = "idle" /\ world = "initial" /\ scan = BlankScan
        /\ req = Request(SearchContext, FALSE, TRUE) /\ pinned = Watermarks
        /\ modelInput = <<>> /\ modelOutput = "pending" /\ result = Reply("Pending")
        /\ memo = BlankMemo /\ cursor = BlankCursor

Start(c, cfgAllow, fallback) ==
    /\ phase \in {"idle", "hot-miss"}
    /\ req' = Request(c, cfgAllow, fallback) /\ pinned' = Watermarks
    /\ LET failure == CASE ~PlanValid(c, cfgAllow) -> "REJECTED"
                          [] Release = 0 /\ Fault # "missing-index-admitted" -> "INDEX_NOT_READY"
                          [] OTHER -> "none"
       IN /\ phase' = IF failure # "none" THEN "done" ELSE IF WantsVector(c) THEN "encode" ELSE "scan"
          /\ result' = IF failure # "none" THEN Reply(failure) ELSE result
    /\ UNCHANGED <<world, scan, modelInput, modelOutput, memo, cursor>>
ScopeContext == [Primary("scope", 3, FALSE) EXCEPT !.selected = {"bm25"}, !.noRerank = TRUE,
                 !.filter.docs = {"a", "b", "foreign", "no-collection", "no-tags", "before", "until"}]
OnlineContext == [Primary("online", 0, FALSE) EXCEPT !.selected = {"dense"}, !.noRerank = TRUE]
Search ==
    \/ Scenario = "hybrid" /\ \E keep, allow, cfg \in BOOLEAN, timeout \in {0, 4} :
        Start([SearchContext EXCEPT !.timeout = timeout, !.allow = allow], cfg, keep)
    \/ Scenario = "hybrid" /\ Start([SearchContext EXCEPT !.k = 1, !.noRerank = TRUE], FALSE, FALSE)
    \/ Scenario = "memo" /\ Start([SearchContext EXCEPT !.noRerank = TRUE], FALSE, FALSE)
    \/ Scenario = "online" /\ Start(OnlineContext, FALSE, FALSE)
    \/ Scenario = "online" /\ phase = "idle" /\ Start([OnlineContext EXCEPT !.selected = {"sparse"}], FALSE, FALSE)
    \/ Scenario = "egress" /\ Start([SearchContext EXCEPT !.allow = TRUE], TRUE, TRUE)
    \/ Scenario = "chunks" /\ Start([SearchContext EXCEPT !.selected = {"bm25"}, !.k = 1,
                                    !.noRerank = TRUE], FALSE, FALSE)
    \/ Scenario = "chunks" /\ Release = 0 /\ Start(OnlineContext, FALSE, FALSE)
    \/ Scenario = "scope" /\ (\E caller \in {"alice", "manager"}, kb \in {"library", "annex"} :
                                 Start([ScopeContext EXCEPT !.caller = caller, !.kb = kb], FALSE, FALSE))
    \/ Scenario = "scope" /\ Start([ScopeContext EXCEPT !.caller = "dana", !.filter.collections = {}], FALSE, FALSE)
    \/ Scenario = "degrade" /\
       \E q \in {"empty", "limited", "round-limit", "channel", "all-down", "disabled"},
          allow \in BOOLEAN, cfg \in BOOLEAN :
          Start([Primary(q, 1, allow) EXCEPT !.selected = IF q = "disabled" THEN Channels ELSE EnabledChannels,
                  !.noRerank = TRUE], cfg, FALSE)
(* Encoding response belongs to the submitted plan and carries its fingerprint.
   The cutover control mutates only acceptance, not the old response's provenance. *)
AcceptEncoding ==
    /\ phase = "encode"
    /\ LET artifact == pinned.encoding IN
       IF GuardedScan \/ (Fault = "stale-encoding" /\ artifact.dim = Watermarks.encoding.dim)
       THEN /\ phase' = "scan" /\ result' = result
            /\ pinned' = IF Fault = "stale-encoding" THEN Watermarks ELSE pinned
            /\ scan' = [scan EXCEPT !.artifact = artifact, !.clock = @ + 1]
       ELSE /\ phase' = "done" /\ result' = Reply("ABORTED")
            /\ UNCHANGED <<pinned, scan>>
    /\ UNCHANGED <<world, req, modelInput, modelOutput, memo, cursor>>
Collect ==
    /\ phase = "scan" /\ GuardedScan
    /\ (~WantsVector(req.context) \/ scan.artifact = Watermarks.encoding \/ Fault = "stale-encoding")
    /\ scan.round = 0 \/ ~CanStopScan
    /\ scan' = ScanRound
    /\ UNCHANGED <<phase, world, req, pinned, modelInput, modelOutput, result, memo, cursor>>
SendRerank ==
    /\ phase = "scan" /\ scan.round > 0 /\ CanStopScan /\ GuardedScan /\ CanDeliverBudget
    /\ ~req.context.noRerank /\ ModelPolicyCurrent /\ RerankWindow # <<>>
    /\ phase' = "model" /\ scan' = [scan EXCEPT !.stageEnd = scan.clock + 2]
    /\ modelInput' = IF Fault = "unfiltered-model" THEN Prefix(scan.rows["bm25"], WindowSize) ELSE RerankWindow
    /\ UNCHANGED <<world, req, pinned, modelOutput, result, memo, cursor>>
TickWhileModel ==
    /\ phase = "model" /\ HasTime /\ scan.clock < scan.stageEnd
    /\ scan' = [scan EXCEPT !.clock = @ + 1]
    /\ UNCHANGED <<phase, world, req, pinned, modelInput, modelOutput, result, memo, cursor>>
ModelReturns ==
    /\ phase = "model" /\ GuardedScan /\ ModelPolicyCurrent
    /\ phase' = "release"
    /\ IF scan.clock >= scan.stageEnd
       THEN /\ modelOutput' = "stage-timeout" /\ UNCHANGED scan
       ELSE /\ scan.clock + 1 < scan.stageEnd /\ scan.clock + 1 < Deadline(req.context)
            /\ (modelOutput' = "temporary" \/
                \E scored \in {Items(modelInput), Items(Tail(modelInput))} :
                    modelOutput' = IF scored = Items(modelInput) THEN "complete" ELSE "mismatch")
            /\ scan' = [scan EXCEPT !.clock = @ + 1]
    /\ UNCHANGED <<world, req, pinned, modelInput, result, memo, cursor>>
(* This bound only caches explicit no-rerank queries. Cached reranked results
   would also need live model pin/route and external policy proof for sent inputs. *)
Finish(r) ==
    /\ result' = r
    /\ phase' = CASE r.code = "OK" /\ req.context.noRerank /\
                     (Scenario = "memo" \/ (Scenario = "online" /\ world = "initial")) -> "memo-ready"
                  [] r.code = "OK" /\ Scenario = "chunks" /\ r.hits # <<>> -> "chunk-link"
                  [] OTHER -> "done"
    /\ memo' = IF phase' = "memo-ready" THEN [context |-> req.context, marks |-> pinned, reply |-> r] ELSE memo
    /\ req' = IF phase' = "chunk-link" THEN [req EXCEPT !.snippets = <<r.hits[1].snippet>>] ELSE req
    /\ UNCHANGED <<world, pinned, scan, modelInput, modelOutput, cursor>>
Blocked == CASE ~Authority -> "AUTHZ_UNAVAILABLE"
                [] ~HasTime -> "DEADLINE_EXCEEDED"
                [] ~CurrentPlan -> "ABORTED"
                [] ~ConsistentScan -> "SOURCE_UNAVAILABLE"
ModelBlocked == CASE ~ModelEnabled -> "MODEL_DISABLED"
                     [] ~EgressProofKnown -> "AUTHZ_UNAVAILABLE"
                     [] OTHER -> "MODEL_PERMISSION_DENIED"
TemporaryFaults == {"temporary", "stage-timeout"}
FallbackWarning == "RERANK_FALLBACK"
ReleaseSearch ==
    /\ phase \in {"scan", "model", "release"}
    /\ LET mayRelease == GuardedScan \/ (Fault = "old-plan" /\ phase = "release" /\ ~CurrentPlan /\
                                        Authority /\ HasTime /\ ConsistentScan) IN
       IF ~mayRelease THEN
          IF Fault = "ignore-authority" /\ ~Authority THEN Finish(Reply("OK")) ELSE Finish(Reply(Blocked))
       ELSE IF ~req.context.noRerank /\ ~ModelPolicyCurrent /\ Fault # "egress-policy-bypass"
            THEN Finish(Reply(ModelBlocked))
       ELSE IF phase = "scan" /\ scan.round > 0 /\ CanStopScan THEN
          IF ~CanDeliverBudget THEN Finish(Reply(IF Limited THEN "CANDIDATE_LIMIT" ELSE "CHANNEL_UNAVAILABLE"))
          ELSE /\ (req.context.noRerank \/ RerankWindow = <<>>)
               /\ Finish(SearchReply(Fused, FALSE, {}))
       ELSE IF phase = "release" THEN
          CASE modelOutput = "complete" -> Finish(SearchReply(ApplyWindow(ModelOrder), TRUE, {}))
            [] req.fallback /\ (Consent \/ Fault = "fallback-consent") /\
                (modelOutput \in TemporaryFaults \/ Fault = "fallback-terminal") ->
                   Finish(SearchReply(IF Fault = "mixed-window" THEN ApplyWindow(ModelOrder) ELSE Fused,
                                      FALSE, {FallbackWarning}))
            [] modelOutput = "mismatch" -> Finish(Reply("MODEL_RESPONSE_MISMATCH"))
            [] modelOutput = "stage-timeout" -> Finish(Reply("RERANK_STAGE_TIMEOUT"))
            [] OTHER -> Finish(Reply("RERANK_UNAVAILABLE"))
       ELSE FALSE

SearchMemo(c) ==
    /\ phase = "memo-ready" /\ c \in Contexts(memo.context)
    /\ LET keyOk == (c = memo.context \/ Fault = "memo-key") /\ SnapshotLive /\
                    (memo.marks = Watermarks \/ (Fault = "hot-memo" /\ world = "hot"))
           hits == {memo.reply.hits[i].id : i \in DOMAIN memo.reply.hits}
           recheck == Authority /\ \A id \in hits : SafeHit(c, id)
       IN /\ result' = IF ~keyOk THEN Reply("MISS")
                       ELSE IF recheck \/ Fault = "memo-no-recheck" THEN [memo.reply EXCEPT !.code = "MEMO_HIT"]
                       ELSE Reply(IF ~Authority THEN "AUTHZ_UNAVAILABLE" ELSE "SOURCE_UNAVAILABLE")
          /\ phase' = IF Scenario = "online" /\ world = "hot" /\ c = memo.context /\ ~keyOk THEN "hot-miss" ELSE "done"
    /\ req' = [req EXCEPT !.context = c]
    /\ scan' = IF phase' = "hot-miss" THEN BlankScan ELSE scan
    /\ UNCHANGED <<world, pinned, modelInput, modelOutput, memo, cursor>>

(* Chunks are authorized against the actual frozen source before positional paging.
   This adapter fixture reserves page envelope/opaque-token bytes separately and
   supplies 4 incremental metadata bytes plus the chunk's UTF-8 payload bytes. *)
ChunkRef == Revision("a", 1)
ChunkBinding(c, ref, gen) == [context |-> c, source |-> ref, gen |-> gen, marks |-> Watermarks]
CursorNow == IF world = "expired" THEN 2 ELSE 0
ToChunk(id) == [id |-> id, ordinal |-> Rows[id].ord, generation |-> Rows[id].gen,
                excerpt |-> S!ReadSpan(RowRef(id), RowSpan(id))]
ChunkRows(c, ref, g) ==
    IF ~CanReadRef(c, ref) \/ c.kb # ref.kb THEN <<>> ELSE
    LET ids == {id \in Ids : RowRef(id) = ref /\ Rows[id].gen = g /\ Rows[id].release = Release /\
                           Rows[id].space = Space /\ Complete(id) /\ SourcesLive(c, id)}
        sorted == SortIds(ids, [a \in ids |-> [b \in ids |-> Rows[a].ord < Rows[b].ord]])
    IN [i \in DOMAIN sorted |-> ToChunk(sorted[i])]
ChunkPage(rows, after) ==
    LET sizes == [i \in DOMAIN rows |-> rows[i].excerpt.span[2] - rows[i].excerpt.span[1] + 4]
    IN P!PageSlice(rows, sizes, after, 2, 14)
PageReply(page) == [Reply("CHUNKS") EXCEPT !.chunks = page.items, !.nextPage = page.more]
ListChunks(c, generation) ==
    /\ Scenario = "chunks" /\ phase \in {"idle", "chunk-link"} /\ c = ChunkContext
    /\ LET g == ActiveGen("a")
           rows == ChunkRows(c, ChunkRef, g)
           page == ChunkPage(rows, 0)
           ok == (generation = 0 \/ generation = g) /\ rows # <<>> /\ ~page.oversized
       IN /\ phase' = IF ok /\ page.more THEN "cursor-ready" ELSE "done"
          /\ result' = IF ok THEN PageReply(page) ELSE Reply("REJECTED")
          /\ cursor' = IF ok /\ page.more THEN P!PageCursor(ChunkBinding(c, ChunkRef, g), page.nextAfter, CursorNow + 2)
                        ELSE cursor
    /\ UNCHANGED <<world, req, pinned, scan, modelInput, modelOutput, memo>>
ContinueListChunks(c) ==
    /\ phase = "cursor-ready" /\ c \in Contexts(cursor.binding.context)
    /\ LET ref == cursor.binding.source
           g == IF Fault = "cursor-generation" THEN cursor.binding.gen ELSE ActiveGen(ref.doc)
           rows == ChunkRows(c, ref, g)
           page == ChunkPage(rows, cursor.after)
           ok == P!PageCursorValid(cursor, ChunkBinding(c, ref, g), CursorNow) /\ Len(rows) > cursor.after /\ ~page.oversized
       IN result' = IF ok THEN PageReply(page) ELSE Reply(IF ~Authority THEN "AUTHZ_UNAVAILABLE" ELSE "ABORTED")
    /\ phase' = "done" /\ req' = [req EXCEPT !.context = c]
    /\ UNCHANGED <<world, pinned, scan, modelInput, modelOutput, memo, cursor>>

(* No search readiness or generation predicate in the evidence path. The long
   fixture is a single 32769-scalar ASCII run, not a 32769-item sequence. *)
EvidenceRef(ref, span) == [source |-> ref, span |-> span]
EvidenceCap == 32 * 1024
EvidenceInputs == {EvidenceRef(Revision("a", 1), span) : span \in {<<0, 10>>, <<0, 6>>, <<10, 11>>,
                           <<1, 6>>, <<2, 6>>, <<0, 8>>, <<10, 10>>, <<10, 12>>}} \cup
                  {EvidenceRef(Revision("a", 2), <<0, 6>>), EvidenceRef(Revision("b", 1), <<0, 6>>),
                   EvidenceRef([Revision("a", 1) EXCEPT !.kb = "annex"], <<0, 6>>),
                   EvidenceRef(Revision("long", 1), <<0, EvidenceCap>>),
                   EvidenceRef(Revision("long", 1), <<0, EvidenceCap + 1>>)}
SpanLength(span) == span[2] - span[1]
GetEvidence(ref) ==
    /\ Scenario = "chunks" /\ phase \in {"idle", "cursor-ready", "chunk-link"} /\ ref \in EvidenceInputs
    /\ phase' = "done"
    /\ LET readable == CanReadRef(SearchContext, ref.source) \/
                       (Fault = "evidence-stale" /\ world = "replace" /\ ref.source = ChunkRef)
       IN result' = IF readable /\ (S!ValidSpan(ref.source, ref.span) \/ (Fault = "evidence-invalid" /\ ref.span = <<2, 6>>))
                    THEN LET span == IF Fault = "evidence-truncate" THEN S!Narrow(ref.source, ref.span, EvidenceCap) ELSE ref.span IN
                         IF SpanLength(span) <= EvidenceCap
                         THEN [Reply("EVIDENCE") EXCEPT !.evidence = S!ReadSpan(ref.source, span)] ELSE Reply("REJECTED")
                    ELSE Reply("REJECTED")
    /\ req' = [req EXCEPT !.evidenceRequests = {ref}]
    /\ UNCHANGED <<world, pinned, scan, modelInput, modelOutput, memo, cursor>>

ChangeWorld ==
    /\ world = "initial"
    /\ CASE Scenario = "hybrid" -> /\ phase \in {"scan", "model", "release"}
                                    /\ world' \in {"withdraw", "replace", "revoke", "cutover", "unknown",
                                                   "gate-closed", "manifest-lost", "model-disabled"}
          [] Scenario = "memo" -> /\ phase = "memo-ready"
                                  /\ world' \in {"withdraw", "replace", "revoke", "cutover", "unknown",
                                                 "gate-closed", "manifest-lost", "expired"}
          [] Scenario = "chunks" -> /\ phase \in {"idle", "cursor-ready", "chunk-link"}
                                    /\ world' \in {"replace", "rotate-generation", "unknown", "gate-closed",
                                                   "no-index", "expired", "withdraw", "revoke"}
          [] Scenario = "online" -> (phase = "encode" /\
               world' \in {IF req.context.selected = {"dense"} THEN "cutover" ELSE "sparse-cutover", "pin-change"}) \/
               (phase = "memo-ready" /\ world' = "hot")
          [] Scenario = "egress" -> /\ phase \in {"model", "release"}
                                   /\ world' \in {"egress-closed", "egress-unknown", "model-disabled"}
          [] OTHER -> FALSE
    /\ UNCHANGED <<phase, req, pinned, scan, modelInput, modelOutput, result, memo, cursor>>
Next == Search \/ AcceptEncoding \/ Collect \/ SendRerank \/ ModelReturns \/ TickWhileModel \/ ReleaseSearch \/ ChangeWorld
        \/ (\E c \in Contexts(memo.context) : SearchMemo(c))
        \/ (\E g \in 0..3 : ListChunks(ChunkContext, g))
        \/ (IF phase = "cursor-ready" THEN (\E c \in Contexts(cursor.binding.context) : ContinueListChunks(c)) ELSE FALSE)
        \/ (\E ref \in EvidenceInputs : GetEvidence(ref))
Spec == Init /\ [][Next]_vars

BoundedWork == /\ scan.round <= RoundCap /\ Cardinality(scan.ids) <= CandidateCap
               /\ scan.clock <= Deadline(req.context)
               /\ result.code = "OK" => Len(result.hits) <= req.k
               /\ \A d \in Docs : Cardinality({i \in DOMAIN result.hits : Rows[result.hits[i].id].doc = d}) <= MaxHitsPerDoc

UnavailableIndexNotSearched == [][(Search /\ Release = 0 /\ PlanValid(req'.context, req'.configAllow)) =>
    /\ phase' = "done" /\ result' = Reply("INDEX_NOT_READY") /\ scan' = BlankScan]_vars

ModelEntry == phase # "model" /\ phase' = "model"
RerankInputSafe == [][ModelEntry =>
    /\ pinned = Watermarks /\ ModelEnabled /\ EgressProofKnown /\ scan.clock < Deadline(req.context)
    /\ modelInput' = Prefix(SelectSeq(Fused, LAMBDA id : MayRerank(id)), WindowSize)
    /\ \A id \in Items(modelInput') : SafeHit(req.context, id) /\ MayRerank(id)]_vars
SearchReleased == phase \in {"scan", "release", "model"} /\ phase' # phase /\ result'.code = "OK"
SearchReleaseCurrent == [][SearchReleased =>
    /\ Authority /\ ConsistentScan /\ pinned = Watermarks /\ scan.clock < Deadline(req.context)
    /\ result'.config = Config /\ PlanValid(req.context, req.configAllow)
    /\ (req.context.noRerank \/ ModelPolicyCurrent)
    /\ \A i \in DOMAIN result'.hits : SafeHit(req.context, result'.hits[i].id)]_vars
ModelResponseCurrent == [][(phase = "model" /\ phase' = "release") =>
    /\ GuardedScan /\ ModelPolicyCurrent
    /\ IF modelOutput' = "stage-timeout" THEN scan.clock >= scan.stageEnd /\ scan.clock < Deadline(req.context)
       ELSE scan'.clock < scan.stageEnd /\ scan'.clock < Deadline(req.context)]_vars
(* Separate rank oracle by distinct allowed IDs before the first occurrence. *)
RankOracle(l, id) == LET rows == scan.rows[l] IN
    IF id \notin Items(rows) THEN 0 ELSE
      LET first == CHOOSE i \in DOMAIN rows : rows[i] = id /\ id \notin Items(Before(rows, i)) IN
        1 + Cardinality({earlier \in Items(Before(rows, first)) : SafeHit(req.context, earlier)})
VisibleRanks == [][SearchReleased => \A i \in DOMAIN result'.hits :
    LET hit == result'.hits[i] IN
      /\ hit.rank = i
      /\ \A l \in Channels : hit.lanes[l] = RankOracle(l, hit.id)
      /\ hit.fused = Contribution("bm25", hit.lanes["bm25"]) + Contribution("dense", hit.lanes["dense"]) +
                    Contribution("sparse", hit.lanes["sparse"])]_vars
LossReasons == (IF ~Enough /\ (scan.capped \/ (StillMore /\ (scan.round = RoundCap \/ Cardinality(scan.ids) = CandidateCap)))
                THEN {"CANDIDATE_LIMIT"} ELSE {}) \cup
               (IF scan.executed # req.context.selected THEN {"CHANNEL_UNAVAILABLE"} ELSE {})
FallbackReturned == SearchReleased /\ FallbackWarning \in result'.warnings
HonestPartial == [][SearchReleased =>
    /\ result'.executed = scan.executed /\ result'.executed # {}
    /\ result'.partial = (result'.warnings # {})
    /\ result'.warnings \ {FallbackWarning} = LossReasons
    /\ result'.partial => Consent]_vars
HitIds(r) == [i \in DOMAIN r.hits |-> r.hits[i].id]
WholeWindow == [][SearchReleased =>
    LET delivered == HitIds(result') IN
      IF result'.reranked THEN /\ modelOutput = "complete" /\ result'.warnings \cap {FallbackWarning} = {}
                              /\ delivered = OutputOrder(ApplyWindow(ModelOrder))
      ELSE /\ delivered = OutputOrder(Fused)
           /\ FallbackReturned = (phase = "release" /\ req.fallback)]_vars
RerankTerminal == [][(phase = "release" /\ phase' # phase /\ modelOutput = "mismatch") => result'.code # "OK"]_vars
MemoBoundAndRechecked == [][(phase = "memo-ready" /\ phase' # phase /\ result'.code = "MEMO_HIT") =>
    /\ req'.context = memo.context /\ memo.marks = Watermarks /\ Authority /\ SnapshotLive
    /\ req'.context.noRerank /\ ~result'.reranked /\ result'.hits = memo.reply.hits
    /\ \A i \in DOMAIN result'.hits : SafeHit(req'.context, result'.hits[i].id)]_vars
ANNCompatible == [][(scan'.round > scan.round /\ WantsVector(req.context)) =>
    /\ scan.artifact = pinned.encoding /\ scan.artifact = Watermarks.encoding
    /\ pinned.release = Release]_vars
OnlinePlanCurrent == [][(SearchReleased /\ Scenario = "online") =>
    IF world = "hot" THEN /\ result'.config = 3 /\ pinned.release = 2 /\ pinned.encoding = InitialEncoding
                          /\ HitIds(result') = <<4, 5>>
    ELSE /\ result'.config = 2 /\ HitIds(result') = <<4>>]_vars
ScopeSafe == [][SearchReleased => \A id \in Items(HitIds(result')) :
    /\ req.context.kb = Kb(Rows[id].doc)
    /\ \A ref \in Actual(id) : ReadGranted(req.context, ref.doc)]_vars
(* A and B exercise both arms of both unions. 13–17 independently violate
   only document membership, collection membership, tags_all, from and until. *)
ScopeFixture == [][(SearchReleased /\ Scenario = "scope") =>
    HitIds(result') = CASE req.context.kb = "annex" -> <<12>>
                       [] req.context.caller = "dana" -> <<4>>
                       [] req.context.caller = "manager" -> <<>>
                       [] OTHER -> <<4, 5>>]_vars

ChunkIdsOf(r) == [i \in DOMAIN r.chunks |-> r.chunks[i].id]
FirstChunk == IF ActiveGen("a") = 2 THEN 4 ELSE 9
SecondChunk == IF ActiveGen("a") = 2 THEN 7 ELSE 10
ChunksBoundAndOrdered == [][(phase # phase' /\ result'.code = "CHUNKS") =>
    /\ \A id \in Items(ChunkIdsOf(result')) : Current(id) /\ Complete(id) /\ SourcesLive(ChunkContext, id)
    /\ Authority
    /\ IF phase = "cursor-ready" THEN
         /\ req'.context = cursor.binding.context /\ cursor.binding.marks = Watermarks
         /\ CursorNow < cursor.expiresAt /\ cursor.binding.gen = ActiveGen("a")
         /\ ChunkIdsOf(result') = <<SecondChunk>> /\ ~result'.nextPage
       ELSE /\ ChunkIdsOf(result') = <<FirstChunk>> /\ result'.nextPage]_vars
(* Literal oracle for A, e-acute, CJK middle, emoji, exclamation. The snippet
   budget cuts inside the 4-byte scalar and must back up to byte 6. *)
OraclePrefix == <<S!Run(65, 1, 1), S!Run(233, 2, 1), S!Run(20013, 3, 1)>>
OracleChunk == OraclePrefix \o <<S!Run(128512, 4, 1)>>
SnippetCoordinates == [][SearchReleased => \A hit \in Items(result'.hits) :
    LET e == hit.snippet IN
    /\ e.source = RowRef(hit.id) /\ S!ValidSpan(e.source, e.span) /\ SpanLength(e.span) <= SnippetBudget
    /\ e.span[1] = RowSpan(hit.id)[1] /\ e.span[2] <= RowSpan(hit.id)[2]
    /\ IF Rows[hit.id].ord = 0 THEN e.span = <<0, 6>> /\ e.text = OraclePrefix
       ELSE e.span = <<10, 11>> /\ e.text = <<S!Run(33, 1, 1)>>]_vars
ChunksCoordinates == [][(phase # phase' /\ result'.code = "CHUNKS") => \A chunk \in Items(result'.chunks) :
    LET e == chunk.excerpt IN
    /\ e.source = ChunkRef /\ chunk.ordinal = Rows[chunk.id].ord
    /\ IF chunk.ordinal = 0 THEN e.span = <<0, 10>> /\ e.text = OracleChunk
       ELSE e.span = <<10, 11>> /\ e.text = <<S!Run(33, 1, 1)>>]_vars
EvidenceCalled(ref) == phase' = "done" /\ phase # "done" /\ ref \in req'.evidenceRequests
EvidenceSourceCurrent == [][(phase # phase' /\ result'.code = "EVIDENCE") =>
    /\ Cardinality(req'.evidenceRequests) = 1 /\ req'.evidenceRequests \subseteq EvidenceInputs
    /\ LET e == result'.evidence
           ref == CHOOSE r \in req'.evidenceRequests : TRUE IN
       /\ e.source = ref.source /\ e.span = ref.span /\ CanReadRef(SearchContext, ref.source)
       /\ S!ValidSpan(ref.source, ref.span) /\ SpanLength(ref.span) <= EvidenceCap
       /\ IF ref.source.doc = "long" THEN e.text = <<S!Run(65, 1, EvidenceCap)>>
          ELSE IF ref.span = <<0, 10>> THEN e.text = OracleChunk
          ELSE IF ref.span = <<10, 11>> THEN e.text = <<S!Run(33, 1, 1)>>
          ELSE IF ref.span = <<1, 6>> THEN e.text = Tail(OraclePrefix)
          ELSE IF ref.source.rev = 2 THEN e.text = <<S!Run(66, 1, 1)>> \o Tail(OraclePrefix)
          ELSE e.text = OraclePrefix]_vars

NoHybridRerank == [][~(SearchReleased /\ result'.reranked /\ result'.executed = Channels /\
    HitIds(result') = <<5, 4, 6>> /\ result'.hits[2].fused = 3 * (RrfScale \div 61))]_vars
NoWholeFallback == [][~(FallbackReturned /\ modelOutput = "temporary" /\
                             HitIds(result') = <<4, 5, 6>> /\ result'.partial /\ ~result'.reranked)]_vars
NoStageFallback == [][~(FallbackReturned /\ modelOutput = "stage-timeout" /\ scan.clock = scan.stageEnd /\
                            HasTime /\ HitIds(result') = <<4, 5, 6>> /\ result'.partial /\ ~result'.reranked)]_vars
NoFallbackDeclined == [][~(phase = "release" /\ phase' = "done" /\ modelOutput = "stage-timeout" /\
                            req.fallback /\ req.configAllow /\ ~req.context.allow /\ result'.code = "RERANK_STAGE_TIMEOUT")]_vars
NoFailClosedMode == [][~(phase = "release" /\ phase' = "done" /\ modelOutput = "temporary" /\
                            Consent /\ ~req.fallback /\ result'.code = "RERANK_UNAVAILABLE")]_vars
NoMismatchRejected == [][~(phase = "release" /\ phase' = "done" /\ modelOutput = "mismatch" /\
                             Consent /\ req.fallback /\ result'.code = "MODEL_RESPONSE_MISMATCH")]_vars
NoDeadlineStopped == [][~(phase = "model" /\ phase' = "done" /\ Consent /\ req.fallback /\
                            scan.clock < scan.stageEnd /\ result'.code = "DEADLINE_EXCEEDED")]_vars
NoTopKTruncation == [][~(SearchReleased /\ result'.hits = <<Hit(4, 1)>> /\
    req.context.k = 1 /\ Cardinality(ScoringIds) > 1)]_vars
NoPartialChannel == [][~(SearchReleased /\ result'.partial /\ result'.warnings = {"CHANNEL_UNAVAILABLE"} /\
                        result'.executed = {"bm25"} /\ Len(result'.hits) = 1)]_vars
(* Exact top-one oracle for synthetic unbounded identical lanes: the only
   visible candidate of limited/round-limit is 4 in batch two; empty ends without it. *)
ExactFixtureTopOne(q) == IF q \in {"limited", "round-limit"} THEN <<4>> ELSE <<>>
NoCandidateLimited == [][~(phase = "scan" /\ phase' = "done" /\ result'.code = "CANDIDATE_LIMIT" /\
                         (scan.capped \/ Cardinality(scan.ids) = CandidateCap) /\
                         Fused = <<>> /\ ExactFixtureTopOne(req.context.query) = <<4>>)]_vars
NoRoundLimited == [][~(phase = "scan" /\ phase' = "done" /\ req.context.query = "round-limit" /\
                     result'.code = "CANDIDATE_LIMIT" /\ Cardinality(scan.ids) < CandidateCap /\
                     Fused = <<>> /\ ExactFixtureTopOne(req.context.query) = <<4>>)]_vars
NoGenuineEmpty == [][~(SearchReleased /\ req.context.query = "empty" /\
    HitIds(result') = ExactFixtureTopOne(req.context.query) /\ ~result'.partial)]_vars
NoMemoHit == [][~(phase = "memo-ready" /\ phase' = "done" /\ result'.code = "MEMO_HIT") ]_vars
NoMemoRevocation == [][~(phase = "memo-ready" /\ phase' = "done" /\ world = "revoke" /\
                        req'.context = memo.context /\ result'.code = "MISS") ]_vars
NoMemoLostManifest == [][~(phase = "memo-ready" /\ phase' = "done" /\ world = "manifest-lost" /\
                          memo.marks = Watermarks /\ result'.code = "SOURCE_UNAVAILABLE") ]_vars
NoHotMemoMiss == [][~(phase = "memo-ready" /\ phase' = "hot-miss" /\ result'.code = "MISS" /\
    memo.marks.release = Release /\ memo.marks.encoding = Watermarks.encoding /\ memo.marks.config # Config)]_vars
NoHotReusedRows == [][~(SearchReleased /\ world = "hot" /\ memo.reply.config = 2 /\ HitIds(memo.reply) = <<4>> /\
                            HitIds(result') = <<4, 5>> /\ result'.config = 3 /\ Release = 2 /\
                            scan.artifact = InitialEncoding)]_vars
OldEncodingStopped == phase = "encode" /\ phase' = "done" /\ pinned.encoding.dim = CurrentEncoding.dim /\
    pinned.encoding # CurrentEncoding /\ scan'.round = 0 /\ scan'.artifact = NoEncoding /\ result'.code = "ABORTED"
NoSameWidthAbort == [][~(OldEncodingStopped /\ world = "cutover" /\ req.context.selected = {"dense"})]_vars
NoVocabularyAbort == [][~(OldEncodingStopped /\ world = "sparse-cutover" /\ req.context.selected = {"sparse"} /\
                            pinned.encoding.dense = CurrentEncoding.dense /\ pinned.encoding.pin = CurrentEncoding.pin)]_vars
NoPinAbort == [][~(OldEncodingStopped /\ world = "pin-change" /\ pinned.release = Release /\ pinned.config = Config /\
                   pinned.encoding.dense = CurrentEncoding.dense /\ pinned.encoding.vocabulary = CurrentEncoding.vocabulary)]_vars
NoFilterIntersection == [][~(SearchReleased /\ req.context = ScopeContext /\ HitIds(result') = <<4, 5>> /\
                                {12, 13, 14, 15, 16, 17} \subseteq scan.ids)]_vars
NoOtherKbRead == [][~(SearchReleased /\ req.context.kb = "annex" /\ HitIds(result') = <<12>>)]_vars
NoDirectRead == [][~(SearchReleased /\ req.context.caller = "dana" /\
    ParentRole(req.context, "library") = "none" /\ HitIds(result') = <<4>> /\
    14 \in scan.ids /\ Matches(req.context, "no-collection") /\ DirectRead(req.context, "no-collection") /\
    ParentDenied(req.context, "no-collection"))]_vars
NoForeignManagerDenied == [][~(SearchReleased /\ req.context.caller = "manager" /\ req.context.kb = "library" /\
    ParentRole(req.context, "annex") = "manager" /\ 4 \in scan.ids /\ HitIds(result') = <<>>)]_vars
NoEgressWindow == [][~(ModelEntry /\ Scenario = "egress" /\ modelInput' = <<4, 7>> /\
                           5 \in Items(Fused) /\ ReadGranted(req.context, "c") /\
                           SendToModel(req.context, Revision("c", 1), "encode") /\ ~MayRerank(5))]_vars
NoRestrictedReadableHit == [][~(SearchReleased /\ Scenario = "egress" /\ result'.reranked /\
                                    5 \in Items(HitIds(result')) /\ 5 \notin Items(modelInput))]_vars
NoLateEgressDenied == [][~(phase = "release" /\ phase' = "done" /\ world = "egress-closed" /\
    modelOutput = "temporary" /\ Consent /\ req.fallback /\ result'.code = "MODEL_PERMISSION_DENIED")]_vars
NoLateEgressUnknown == [][~(phase = "release" /\ phase' = "done" /\ world = "egress-unknown" /\
    modelOutput = "temporary" /\ Consent /\ req.fallback /\ result'.code = "AUTHZ_UNAVAILABLE")]_vars
NoLateModelDisabled == [][~(phase = "release" /\ phase' = "done" /\ world = "model-disabled" /\
    modelOutput = "temporary" /\ Consent /\ req.fallback /\ result'.code = "MODEL_DISABLED")]_vars
NoSecondChunkPage == [][~(phase = "cursor-ready" /\ phase' = "done" /\ result'.code = "CHUNKS")]_vars
NoStaleChunkPageAbort == [][~(phase = "cursor-ready" /\ phase' = "done" /\ world = "rotate-generation" /\
                            req'.context = cursor.binding.context /\ result'.code = "ABORTED")]_vars
NoExpiredChunkPage == [][~(phase = "cursor-ready" /\ phase' = "done" /\ world = "expired" /\
                            req'.context = cursor.binding.context /\ result'.code = "ABORTED")]_vars
IndexNotReady == phase = "idle" /\ Release = 0 /\ Search /\ phase' = "done" /\ result'.code = "INDEX_NOT_READY"
NoIndexNotReady == [][~(IndexNotReady /\ req'.context.selected = {"bm25"})]_vars
NoVectorIndexNotReady == [][~(IndexNotReady /\ req'.context.selected = {"dense"})]_vars
NoEvidenceWithoutIndex == [][~(phase = "idle" /\ phase' = "done" /\ result'.code = "EVIDENCE" /\
                              Release = 0 /\ result'.evidence.source = ChunkRef)]_vars
NoEvidenceDependencyDenial == [][~(EvidenceCalled(EvidenceRef(Revision("b", 1), <<0, 6>>)) /\ world = "withdraw" /\
                                  Published("b") = 1 /\ result'.code = "REJECTED")]_vars
NoLinkedExcerpt == [][~(phase = "cursor-ready" /\ Len(req.snippets) = 1 /\ result.code = "CHUNKS" /\
    EvidenceCalled(EvidenceRef(ChunkRef, <<0, 6>>)) /\ result'.code = "EVIDENCE" /\
    result'.evidence = req.snippets[1] /\ result.chunks[1].excerpt.text = OracleChunk /\
    Prefix(result.chunks[1].excerpt.text, Len(req.snippets[1].text)) = req.snippets[1].text)]_vars
NoEvidenceByteLimit == [][~(EvidenceCalled(EvidenceRef(Revision("long", 1), <<0, EvidenceCap>>)) /\
    result'.code = "EVIDENCE" /\ result'.evidence.span = <<0, EvidenceCap>>)]_vars
NoEvidenceTooLarge == [][~(EvidenceCalled(EvidenceRef(Revision("long", 1), <<0, EvidenceCap + 1>>)) /\
    result'.code = "REJECTED")]_vars
NoInvalidEvidence == [][~(EvidenceCalled(EvidenceRef(ChunkRef, <<2, 6>>)) /\ world = "initial" /\
    result'.code = "REJECTED")]_vars
NoStaleEvidence == [][~(EvidenceCalled(EvidenceRef(ChunkRef, <<0, 6>>)) /\ world = "replace" /\
    result'.code = "REJECTED")]_vars
=============================================================================
