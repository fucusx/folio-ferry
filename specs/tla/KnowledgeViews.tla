------------------------- MODULE KnowledgeViews ------------------------------
EXTENDS Naturals, FiniteSets, Sequences
P == INSTANCE ReadPaging

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"wiki", "ordering", "wiki-cursor", "graph", "index", "list"}
ASSUME Fault \in {"none", "late-build", "discard-active", "lose-unquoted", "stale-activation",
                 "hidden-bridge", "dangling-edges", "overwrite-hidden", "stale-wiki-page", "stale-build-cas",
                 "internal-state", "page-before-auth", "reverse-tie", "list-without-publish", "fresh-fallback",
                 "trust-anchor", "graph-trust-anchor", "graph-fresh-fallback", "wiki-unbound", "wiki-section-cursor",
                 "graph-ignore-edge-bytes", "graph-hidden-partial", "hide-compatible-view", "list-old-release-active",
                 "slot-as-generation-id"}
Target == IF Scenario \in {"graph", "index"} THEN Scenario ELSE "wiki"
MaxAttempts == IF Scenario \in {"wiki", "list"} THEN 1 ELSE 2

(* One anchor/slot per target, explored in separate configs. Every effective
   publication revision, config change, and authorization observation is an
   input. Lease reclamation, model validity and evidence-coordinate validation
   are boundary decisions (see JobScheduler and Publication for their protocols).
   Requests are serialized against new admission/assembly for the finite read
   projection; activation and external invalidation can still race a pending
   delivery. Caller and delegation are trusted authorization-adapter outputs,
   not client-supplied ReadMeta identities; anchor and generation selectors are
   untrusted. Cursor bindings model opaque handles, not their representation.
   A single world transition bounds policy/content changes and clock advance;
   retained handles stand for one earlier page per read surface. Graph query
   parameters are normalized by the input adapter and range over the fixture
   below, not the production ceilings. No fairness/progress, encoding, or real
   model-output claim. *)
A == <<"anchor", 1>>
B == <<"extra", 1>>
F == <<"foreign", 1>>
Seqs == 1..2
GenerationKeys == 0..2
GenerationId(slot) == 2 * slot
Sections == <<"intro", "details">>
Nodes == {1, 2, 3, 4}
Edge(src, dst, predicate) == [src |-> src, dst |-> dst, predicate |-> predicate]
Graph == <<Edge(1, 2, "a"), Edge(2, 3, "a"), Edge(3, 1, "a"), Edge(1, 4, "b")>>
Edges == DOMAIN Graph
Items(s) == {s[i] : i \in DOMAIN s}

VARIABLES latest, generations, active, world, pending, wikiCursor, listCursor, output
vars == <<latest, generations, active, world, pending, wikiCursor, listCursor, output>>

Published(d) == CASE d = "anchor" /\ world = "anchor-withdraw" -> 0
                     [] d = "extra" /\ world = "withdraw" -> 0
                     [] d = "extra" /\ world = "replace" -> 2
                     [] OTHER -> 1
AnchorHead == IF world \in {"anchor-head", "anchor-withdraw"} THEN 2 ELSE 1
Config == IF world \in {"hot-config", "cutover"} THEN 2 ELSE 1
(* The old slot is retained for history after cutover. Copying valid views
   into the new release is checked by Migration and EngineComposition. *)
PhysicalRelease == IF world = "cutover" THEN 2 ELSE 1
Epoch == IF world \in {"revoked", "reader-denied", "unknown", "hidden-item", "hidden-edge", "policy"} THEN 2 ELSE 1
Now == IF world = "expired" THEN 2 ELSE 0
Content == IF world \in {"replace", "withdraw", "anchor-withdraw"} THEN 2 ELSE 1
Stamp == <<Config, PhysicalRelease, Epoch, Content>>
Known == world # "unknown"
Enabled == world # "disabled"
ModelAllowed(t) == t = "index" \/ world # "model-off"
ReadAllowed(c, s) == /\ Known
    /\ ~(s[1] = "extra" /\ (world = "revoked" \/ (world = "reader-denied" /\ c # "worker")))
MayPublish(c) == Known /\ c # "reader" /\ ~(world = "revoked" /\ c = "worker")
Live(c, sources) == \A s \in sources : s # F /\ Published(s[1]) = s[2] /\ ReadAllowed(c, s)

(* Manual authority is exactly the validated author declaration; the compiler's
   ledger is what was actually read, which need not equal the output citations.
   Both products cite A only; a generated product can still depend on B. *)
Citations == {A}
BlankGeneration == [kind |-> "none", status |-> "unused", config |-> 0, release |-> 0, head |-> 0, expected |-> 0,
                    planned |-> {}, readLedger |-> {}, manifest |-> {}, lease |-> 0,
                    leaseEpoch |-> 0, shape |-> "valid"]
BlankTicket == P!PageCursor(<<>>, 0, 0)
BlankQuery == [method |-> "none", caller |-> "reader", delegation |-> "direct", gen |-> 0,
               requested |-> 0, anchor |-> A, stamp |-> <<>>, section |-> 0,
               node |-> 0, hops |-> 0, limit |-> 0, budget |-> 0, predicates |-> {}]
Reply(code) == [code |-> code, gen |-> 0, ids |-> <<>>, seqs |-> <<>>, sources |-> <<>>, states |-> <<>>,
                sections |-> <<>>, nodes |-> <<>>, edges |-> <<>>, partial |-> FALSE, nextPage |-> FALSE]
Init == /\ latest = 0 /\ active = 0 /\ world = "initial"
        /\ generations = [n \in GenerationKeys |-> BlankGeneration]
        /\ pending = BlankQuery /\ wikiCursor = BlankTicket /\ listCursor = BlankTicket /\ output = Reply("Pending")

BuildInput(kind, options, expected, shape) ==
    [kind |-> kind, additional |-> options, expected |-> expected, shape |-> shape,
     caller |-> "editor", head |-> AnchorHead, cfg |-> Config, anchor |-> A]
Sources(r) == {r.anchor} \cup r.additional
ShapeValid(t, shape) == shape = "valid" \/ (t = "graph" /\ shape = "dangling" /\ Fault = "dangling-edges")
ManifestFor(r) == IF r.kind = "manual" THEN Sources(r) ELSE {}
Reserve(r) ==
    /\ pending = BlankQuery /\ latest < MaxAttempts /\ Enabled /\ MayPublish(r.caller)
    /\ r.head = AnchorHead /\ r.cfg = Config /\ r.anchor = A
    /\ Live(r.caller, Sources(r))
    /\ IF r.kind = "manual" THEN
          /\ r.expected = latest \/ Fault = "stale-build-cas"
          /\ ShapeValid(Target, r.shape)
          /\ latest = 0 \/ Fault = "overwrite-hidden" \/ Live(r.caller, generations[latest].planned)
       ELSE /\ ModelAllowed(Target) /\ (Target # "index" \/ r.additional = {})
    /\ latest' = latest + 1
    /\ generations' = [generations EXCEPT ![latest'] =
         [kind |-> r.kind, status |-> "building", config |-> r.cfg, release |-> PhysicalRelease, head |-> r.head,
          planned |-> Sources(r), readLedger |-> {}, manifest |-> ManifestFor(r), expected |-> r.expected,
          lease |-> 1, leaseEpoch |-> 1, shape |-> r.shape]]
    /\ output' = [Reply("ACCEPTED") EXCEPT !.gen = GenerationId(latest')]
    /\ UNCHANGED <<active, world, pending, wikiCursor, listCursor>>
Compile(t, r) == t = Target /\ r.kind = "compile" /\ Reserve(r)
AutoCompile(t) == t = "wiki" /\ t = Target /\ latest = 0 /\ world = "publish-trigger"
                  /\ Reserve(BuildInput("auto", {B}, 0, "valid"))
PutWiki(r) == Target = "wiki" /\ r.kind = "manual" /\ Reserve(r)
PutGraph(r) == Target = "graph" /\ r.kind = "manual" /\ Reserve(r)

CurrentLease(g) == g.lease = g.leaseEpoch
CanAssemble(g) == /\ Enabled /\ g.config = Config /\ g.release = PhysicalRelease
                  /\ CurrentLease(g) /\ MayPublish("worker")
                  /\ Live("worker", g.planned) /\ (g.kind = "manual" \/ ModelAllowed(Target))
Assemble(s) == LET g == generations[s] IN
    /\ pending = BlankQuery /\ g.status = "building" /\ CanAssemble(g)
    /\ generations' = [generations EXCEPT ![s].status = "ready", ![s].readLedger = g.planned,
                        ![s].manifest = IF Fault = "lose-unquoted" THEN Citations ELSE g.planned]
    /\ UNCHANGED <<latest, active, world, pending, wikiCursor, listCursor, output>>
LoseLease(s) ==
    /\ Scenario # "wiki-cursor" /\ pending = BlankQuery
    /\ generations[s].status = "ready" /\ generations[s].leaseEpoch = 1
    /\ generations' = [generations EXCEPT ![s].leaseEpoch = 2]
    /\ UNCHANGED <<latest, active, world, pending, wikiCursor, listCursor, output>>
AttemptStops(s, terminal) ==
    /\ Scenario # "wiki-cursor" /\ pending = BlankQuery /\ generations[s].status \in {"building", "ready"}
    /\ LET discard == Fault = "discard-active" /\ s = latest /\ active # 0 IN
          /\ active' = IF discard THEN 0 ELSE active
          /\ generations' = [i \in GenerationKeys |-> IF i = s THEN [generations[i] EXCEPT !.status = terminal]
                                ELSE IF discard /\ i = active THEN [generations[i] EXCEPT !.status = "obsolete"]
                                ELSE generations[i]]
    /\ UNCHANGED <<latest, world, pending, wikiCursor, listCursor, output>>
PayloadValid(g) == g.shape = "valid" \/ Fault = "dangling-edges"
Activate(s) == LET g == generations[s] IN
    /\ g.status = "ready" /\ (s = latest \/ Fault = "late-build")
    /\ Citations \subseteq g.readLedger /\ PayloadValid(g)
    /\ CanAssemble(g) \/ (Fault = "stale-activation" /\ world \in {"withdraw", "replace", "revoked"})
    /\ active' = s
    /\ generations' = [n \in GenerationKeys |-> IF n = s THEN [g EXCEPT !.status = "active"]
                           ELSE IF n = active /\ n # 0 THEN [generations[n] EXCEPT !.status = "obsolete"]
                           ELSE generations[n]]
    /\ UNCHANGED <<latest, world, pending, wikiCursor, listCursor, output>>

(* IDs are globally distinct while build sequences are slot-local. The list
   scenario adds two pre-existing slots: an active INDEX and a GRAPH attempt
   that becomes invisible to the editor when B is revoked. Their histories are adapter
   inputs, not executable builds. Public states do not expose assembly. *)
PublicState(status, inSlot) == IF inSlot THEN "GEN_ACTIVE" ELSE
    CASE status \in {"building", "ready"} -> "GEN_BUILDING"
      [] status \in {"active", "obsolete"} -> "GEN_OBSOLETE"
      [] status = "failed" -> "GEN_FAILED"
      [] status = "cancelled" -> "GEN_CANCELLED"
      [] OTHER -> "GEN_UNSPECIFIED"
Meta(id, s, t, sources, status, release, inSlot) ==
    [id |-> id, seq |-> s, target |-> t, sources |-> sources, status |-> status,
     release |-> release, inSlot |-> inSlot]
GenerationRows ==
    [s \in 1..latest |-> LET g == generations[s] IN
        Meta(GenerationId(s), s, Target, g.planned, g.status, g.release, active = s)]
    \o (IF Scenario = "list" THEN <<Meta(1, 1, "index", {A}, "active", 1, TRUE),
                                      Meta(3, 2, "graph", {A, B}, "failed", 1, FALSE)>> ELSE <<>>)
Precedes(a, b) == a.seq > b.seq \/ (a.seq = b.seq /\ a.id < b.id)
Before(a, b) == IF Fault = "reverse-tie" /\ a.seq = b.seq THEN a.id > b.id ELSE Precedes(a, b)
OrderedRows(rows) == [i \in DOMAIN rows |-> CHOOSE r \in Items(rows) :
    Cardinality({other \in Items(rows) : Before(other, r)}) = i - 1]
MayList(c, r) == Live(c, r.sources)
ListBinding(c, t) == <<"list-generations", A[1], c, "direct", t, Stamp, latest, active>>
ListCandidates(t) == SelectSeq(OrderedRows(GenerationRows), LAMBDA r : t = "all" \/ r.target = t)
ListVisible(c, t) == SelectSeq(ListCandidates(t), LAMBDA r : MayList(c, r))
ListSlice(c, t, after) == LET rows == IF Fault = "page-before-auth" THEN ListCandidates(t) ELSE ListVisible(c, t)
                         IN P!PageSlice(rows, [i \in DOMAIN rows |-> 1], after,
                                      IF Scenario = "list" THEN 1 ELSE 2, 2)
ListReply(rows, more) == [Reply("GENERATIONS") EXCEPT !.ids = [i \in DOMAIN rows |-> rows[i].id],
    !.seqs = [i \in DOMAIN rows |-> rows[i].seq], !.sources = [i \in DOMAIN rows |-> rows[i].sources],
    !.states = [i \in DOMAIN rows |-> LET r == rows[i] IN
        IF Fault = "internal-state" THEN r.status
        ELSE PublicState(r.status, r.inSlot /\ (r.release = PhysicalRelease \/ Fault = "list-old-release-active"))],
    !.nextPage = more]
ObserveGenerations(c, t, continuation) == /\ pending = BlankQuery
    /\ LET binding == ListBinding(c, t)
           valid == ~continuation \/ P!PageCursorValid(listCursor, binding, Now)
           allowed == MayPublish(c) \/ Fault = "list-without-publish"
           page == ListSlice(c, t, IF continuation /\ valid THEN listCursor.after ELSE 0)
           rows == SelectSeq(page.items, LAMBDA r : MayList(c, r))
       IN /\ output' = IF ~valid THEN Reply("ABORTED") ELSE IF ~allowed THEN Reply("REJECTED")
                       ELSE IF page.oversized THEN Reply("RESOURCE_EXHAUSTED") ELSE ListReply(rows, page.more)
          /\ listCursor' = IF valid /\ allowed /\ page.more THEN P!PageCursor(binding, page.nextAfter, Now+1)
                           ELSE listCursor
    /\ UNCHANGED <<latest, generations, active, world, pending, wikiCursor>>

Requested(id) ==
    IF id = 0 \/ Fault \in {"fresh-fallback", "graph-fresh-fallback"} THEN active
    ELSE IF Fault = "slot-as-generation-id" THEN IF id \in GenerationKeys THEN id ELSE 0
    ELSE LET matches == {s \in 1..latest : GenerationId(s) = id} IN
         IF matches = {} THEN 0 ELSE CHOOSE s \in matches : TRUE
AnchorMatches(anchor) == anchor = A /\ Published(A[1]) = A[2]
Readable(c, id) == /\ id # 0 /\ id = active /\ Enabled /\ Known
    /\ generations[id].release = PhysicalRelease /\ Live(c, generations[id].manifest)
    /\ (Fault # "hide-compatible-view" \/ generations[id].config = Config)
CanStart(q) == pending = BlankQuery /\ q.gen \in GenerationKeys
BeginRead(q) ==
    /\ CanStart(q)
    /\ pending' = q
    /\ UNCHANGED <<latest, generations, active, world, wikiCursor, listCursor, output>>
ReadWiki(c, generation, anchor, section) ==
    LET q == [BlankQuery EXCEPT !.method = "wiki", !.caller = c, !.gen = Requested(generation),
                    !.requested = generation, !.anchor = anchor, !.section = section, !.stamp = Stamp] IN
      /\ Target = "wiki" /\ BeginRead(q)
WikiBinding(q, stamp, gen) == <<"read-wiki", q.caller, q.delegation, q.anchor, stamp, gen>>
ContinueWiki(c, delegation, generation, anchor, section) ==
    LET q == [BlankQuery EXCEPT !.method = "wiki-page", !.caller = c, !.delegation = delegation,
                 !.gen = wikiCursor.binding[6], !.requested = generation, !.anchor = anchor,
                 !.section = section, !.stamp = Stamp] IN
      /\ Target = "wiki" /\ wikiCursor # BlankTicket /\ BeginRead(q)
WikiCursorValid(q) == /\ q.requested \in {0, GenerationId(q.gen)}
    /\ P!PageCursorValid(wikiCursor, WikiBinding(q, Stamp, active), Now)
WikiPage(q) == LET rows == IF q.section = 0 THEN Sections ELSE <<Sections[q.section]>> IN
    P!PageSlice(rows, [i \in DOMAIN rows |-> 1], IF q.method = "wiki-page" THEN wikiCursor.after ELSE 0, 1, 1)
WikiResult(q) ==
    LET continuing == q.method = "wiki-page"
        readable == Readable(q.caller, q.gen) /\ q.stamp = Stamp /\ (AnchorMatches(q.anchor) \/ Fault = "trust-anchor")
        ok == IF ~continuing THEN readable
              ELSE IF Fault = "stale-wiki-page" THEN q.caller = wikiCursor.binding[2]
              ELSE readable /\ (Fault = "wiki-unbound" \/ WikiCursorValid(q))
        page == WikiPage(q)
    IN IF continuing /\ q.section # 0 /\ Fault # "wiki-section-cursor" THEN Reply("INVALID_ARGUMENT")
       ELSE IF ~ok THEN Reply(IF continuing THEN "ABORTED" ELSE "NO_VIEW")
       ELSE IF page.oversized THEN Reply("RESOURCE_EXHAUSTED")
       ELSE [Reply("WIKI") EXCEPT !.gen = GenerationId(q.gen), !.sections = page.items, !.nextPage = page.more]

(* The item-evidence proof is an additional boundary, independent of the
   whole-generation ACL (e.g. a node whose evidence can no longer be attested).
   Fixture contains a directed cycle and a second edge from node 1. IDs within
   each adjacency list already follow (predicate, toId, edgeId) order. *)
NodeVisible(n) == n \in Nodes /\ ~(n = 2 /\ world = "hidden-item")
StoredEdges(g) == IF g.shape = "dangling" THEN Append(Graph, Edge(1, 5, "a")) ELSE Graph
EdgeVisible(e, predicates) == (predicates = {} \/ e.predicate \in predicates) /\
    NodeVisible(e.src) /\ NodeVisible(e.dst) /\ ~(world = "hidden-edge" /\ e.src = 2 /\ e.dst = 3)
RECURSIVE FromFrontier(_, _, _, _)
FromFrontier(es, frontier, predicates, bridge) ==
    IF frontier = <<>> THEN <<>> ELSE
      SelectSeq([i \in DOMAIN es |-> i], LAMBDA i : LET e == es[i] IN e.src = Head(frontier) /\
            (IF bridge THEN predicates = {} \/ e.predicate \in predicates ELSE EdgeVisible(e, predicates))) \o
      FromFrontier(es, Tail(frontier), predicates, bridge)
RECURSIVE Walk(_, _, _, _, _, _)
Walk(es, predicates, reached, frontier, hops, bridge) ==
    IF hops = 0 \/ frontier = <<>> THEN reached ELSE
      LET outgoing == FromFrontier(es, frontier, predicates, bridge)
          destinations == [i \in DOMAIN outgoing |-> es[outgoing[i]].dst]
          unseen == SelectSeq([i \in DOMAIN destinations |-> i], LAMBDA i :
              destinations[i] \notin (Items(reached) \cup Items(SubSeq(destinations, 1, i - 1))))
          next == [i \in DOMAIN unseen |-> destinations[unseen[i]]]
      IN Walk(es, predicates, reached \o next, next, hops - 1, bridge)
(* Synthetic encoded incremental costs in bytes (including per-item framing).
   q.budget is the residual after the fixed response envelope. Nodes are packed
   before edges; only edges with retained endpoints are eligible for packing. *)
NodeBytes == <<2, 3, 4, 5>>
EdgeBytes == <<2, 4, 6, 3>>
RECURSIVE Bytes(_, _)
Bytes(ids, sizes) == IF ids = <<>> THEN 0 ELSE sizes[Head(ids)] + Bytes(Tail(ids), sizes)
GraphResult(q) ==
    IF q.stamp # Stamp \/ ~Readable(q.caller, q.gen) \/ ~(AnchorMatches(q.anchor) \/ Fault = "graph-trust-anchor")
    THEN Reply("NO_VIEW") ELSE
      LET es == StoredEdges(generations[q.gen])
          all == IF q.node = 0 THEN SelectSeq(<<1, 2, 3, 4>>, LAMBDA n : NodeVisible(n))
                 ELSE IF ~NodeVisible(q.node) THEN <<>>
                 ELSE SelectSeq(Walk(es, q.predicates, <<q.node>>, <<q.node>>, q.hops,
                                      Fault = "hidden-bridge"), LAMBDA n : NodeVisible(n))
          takeNodes == P!PageSlice(all, [i \in DOMAIN all |-> NodeBytes[all[i]]], 0, q.limit, q.budget)
          nodes == takeNodes.items
          expanded == IF q.node = 0 \/ ~NodeVisible(q.node) THEN <<>> ELSE
              Walk(es, q.predicates, <<q.node>>, <<q.node>>, q.hops - 1, FALSE)
          eligible == SelectSeq(FromFrontier(es, expanded, q.predicates, FALSE),
                                LAMBDA i : {es[i].src, es[i].dst} \subseteq Items(nodes))
          edgeBudget == IF Fault = "graph-ignore-edge-bytes" THEN q.budget ELSE q.budget - Bytes(nodes, NodeBytes)
          takeEdges == P!PageSlice(eligible, [i \in DOMAIN eligible |-> EdgeBytes[eligible[i]]], 0, 3, edgeBudget)
      IN [Reply("GRAPH") EXCEPT !.gen = GenerationId(q.gen), !.nodes = nodes, !.edges = takeEdges.items,
          !.partial = Len(all) > Len(nodes) \/ Len(eligible) > Len(takeEdges.items) \/
                      (Fault = "graph-hidden-partial" /\ world \in {"hidden-item", "hidden-edge"})]
ExploreGraph(c, gen, anchor, node, hops, limit, predicates, budget) ==
    LET q == [BlankQuery EXCEPT !.method = "graph", !.caller = c, !.gen = Requested(gen),
                  !.requested = gen, !.anchor = anchor, !.stamp = Stamp, !.node = node, !.hops = hops,
                  !.limit = limit, !.predicates = predicates, !.budget = budget] IN
      /\ Target = "graph" /\ BeginRead(q)
ReadResult ==
    /\ pending # BlankQuery /\ pending' = BlankQuery
    /\ output' = IF pending.method = "graph" THEN GraphResult(pending) ELSE WikiResult(pending)
    /\ wikiCursor' = IF output'.nextPage THEN P!PageCursor(WikiBinding(pending, Stamp, active), 1, Now+1)
                     ELSE wikiCursor
    /\ UNCHANGED <<latest, generations, active, world, listCursor>>

ChangeWorld ==
    /\ world = "initial"
    /\ world' \in CASE Scenario = "wiki-cursor" -> IF wikiCursor # BlankTicket THEN {"expired", "policy"} ELSE {}
                     [] Scenario = "list" -> IF latest # 0 THEN {"revoked", "expired"} ELSE {}
                     [] latest = 0 -> {"model-off", "disabled"} \cup (IF Scenario = "wiki" THEN {"publish-trigger"} ELSE {})
                     [] Scenario = "ordering" -> {"reader-denied"}
                     [] OTHER -> {"withdraw", "replace", "reader-denied", "revoked", "unknown",
                                  "anchor-head", "anchor-withdraw"}
                           \cup (IF active # 0 THEN {"hot-config", "cutover"} ELSE {})
                           \cup (IF Target = "graph" /\ active # 0 THEN {"hidden-item", "hidden-edge"} ELSE {})
    /\ UNCHANGED <<latest, generations, active, pending, wikiCursor, listCursor, output>>
Variants(r) == {r, [r EXCEPT !.head = 0], [r EXCEPT !.cfg = 0], [r EXCEPT !.anchor = <<"anchor", 2>>]}
FreshSelectors == {<<0, A>>} \cup (IF active = 0 THEN {} ELSE {<<0, <<"anchor", 2>>>>, <<0, F>>})
    \cup {<<GenerationId(s), A>> : s \in 1..latest}
ListRequests == IF Scenario = "list" THEN
    {<<"editor", "all", FALSE>>, <<"editor", "wiki", FALSE>>, <<"editor", "graph", FALSE>>,
     <<"reader", "all", FALSE>>} \cup
    (IF listCursor # BlankTicket THEN {<<"editor", "all", TRUE>>, <<"editor", "wiki", TRUE>>} ELSE {})
    ELSE {<<"editor", Target, FALSE>>}
WikiContinuationInputs == {<<"reader", "direct", 0, A, 0>>, <<"editor", "direct", 0, A, 0>>,
    <<"reader", "direct", GenerationId(active), A, 0>>,
    <<"reader", "delegated", 0, A, 0>>, <<"reader", "direct", GenerationId(3 - active), A, 0>>,
    <<"reader", "direct", 0, F, 0>>, <<"reader", "direct", 0, A, 2>>}
GraphInputs == {<<0, 1, 2, {}, 32>>, <<1, 2, 4, {}, 32>>, <<1, 2, 2, {"a"}, 32>>, <<2, 1, 4, {}, 32>>,
                 <<1, 3, 4, {}, 32>>, <<1, 2, 4, {}, 16>>, <<1, 2, 4, {}, 10>>}
Next == \/ Scenario \notin {"wiki-cursor", "list"} /\ \E refs \in {{}, {B}, {F}} :
               \E r \in Variants(BuildInput("compile", refs, 0, "valid")) : Compile(Target, r)
        \/ AutoCompile(Target)
        \/ \E n \in 0..latest, refs \in (IF Scenario = "wiki" THEN {{}, {B}} ELSE {{}}) :
               \E r \in Variants(BuildInput("manual", refs, n, "valid")) : PutWiki(r)
        \/ \E n \in 0..latest, shape \in {"valid", "dangling"} :
               \E r \in Variants(BuildInput("manual", {}, n, shape)) : PutGraph(r)
        \/ \E s \in Seqs : Assemble(s) \/ LoseLease(s) \/ Activate(s) \/
                            AttemptStops(s, "failed") \/ AttemptStops(s, "cancelled")
        \/ ChangeWorld \/ ReadResult
        \/ \E r \in ListRequests : ObserveGenerations(r[1], r[2], r[3])
        \/ Scenario # "list" /\ \E sel \in FreshSelectors, section \in {0, 2} : ReadWiki("reader", sel[1], sel[2], section)
        \/ Scenario \in {"wiki", "wiki-cursor"} /\
           \E c \in WikiContinuationInputs : ContinueWiki(c[1], c[2], c[3], c[4], c[5])
        \/ \E sel \in FreshSelectors :
           \E spec \in (IF sel = <<0, A>> THEN GraphInputs ELSE {<<1, 2, 4, {}, 32>>}) :
               ExploreGraph("reader", sel[1], sel[2], spec[1], spec[2], spec[3], spec[4], spec[5])
Spec == Init /\ [][Next]_vars
ProtocolState == <<latest, generations, active, world, pending, wikiCursor, listCursor>>

SlotConsistent == /\ active \in 0..latest /\ latest \in 0..MaxAttempts /\ generations[0] = BlankGeneration
    /\ {s \in Seqs : generations[s].status = "active"} = (IF active = 0 THEN {} ELSE {active})
    /\ \A s \in Seqs : (generations[s].status = "unused") = (s > latest)
CompleteManifest == \A s \in Seqs : generations[s].status \in {"ready", "active", "obsolete"} =>
    /\ generations[s].manifest = generations[s].readLedger
    /\ generations[s].readLedger = generations[s].planned
    /\ Citations \subseteq generations[s].manifest
    /\ (Target = "index" => generations[s].manifest = {A})
GraphIntegrity == Target = "graph" => \A s \in Seqs : generations[s].status \in {"ready", "active", "obsolete"} =>
    \A i \in DOMAIN StoredEdges(generations[s]) : LET edge == StoredEdges(generations[s])[i] IN
      edge.src \in Nodes /\ edge.dst \in Nodes
ActivationFresh == [][(active' # active /\ active' # 0) =>
    LET g == generations[active'] IN
      /\ active' = latest /\ g.status = "ready" /\ g.lease = g.leaseEpoch
      /\ Enabled /\ g.config = Config /\ g.release = PhysicalRelease
      /\ MayPublish("worker") /\ Live("worker", g.readLedger)
      /\ g.kind = "manual" \/ ModelAllowed(Target)]_vars
AttemptKeepsActive == [][((\E s \in Seqs : generations[s].status \in {"building", "ready"} /\
                             generations'[s].status \in {"failed", "cancelled"}) => active' = active)]_vars
BuildCAS == [][(latest' # latest) => LET g == generations'[latest'] IN
    /\ latest' = latest + 1 /\ g.head = AnchorHead /\ g.config = Config
    /\ g.kind = "manual" => g.expected = latest]_vars
LatestNotHidden == [][(latest' > latest /\ generations'[latest'].kind = "manual" /\ latest # 0) =>
    Live("editor", generations[latest].planned)]_vars
ExpectedRows(c, t) == LET visible == {r \in Items(GenerationRows) :
    (t = "all" \/ r.target = t) /\ Live(c, r.sources)} IN
    [i \in 1..Cardinality(visible) |-> CHOOSE r \in visible :
        Cardinality({other \in visible : Precedes(other, r)}) = i - 1]
ExpectedPage(c, t, continuation) ==
    LET rows == ExpectedRows(c, t)
        after == IF continuation THEN listCursor.after ELSE 0
        cap == IF Scenario = "list" THEN 1 ELSE 2
        stop == IF after+cap < Len(rows) THEN after+cap ELSE Len(rows)
    IN [i \in 1..(stop-after) |-> rows[after+i]]
GenerationListVisible == [][\A req \in ListRequests :
    ObserveGenerations(req[1], req[2], req[3]) /\ output'.code = "GENERATIONS" =>
    LET rows == ExpectedPage(req[1], req[2], req[3]) IN
    /\ MayPublish(req[1])
    /\ Len(output'.ids) = Len(rows)
    /\ output'.nextPage = (Len(ExpectedRows(req[1], req[2])) >
                         (IF req[3] THEN listCursor.after ELSE 0) + Len(rows))
    /\ \A i \in DOMAIN rows :
          /\ output'.ids[i] = rows[i].id /\ output'.seqs[i] = rows[i].seq
          /\ output'.sources[i] = rows[i].sources
          /\ output'.states[i] = PublicState(rows[i].status, rows[i].inSlot /\ rows[i].release = PhysicalRelease)]_vars
ViewReleased == pending # BlankQuery /\ pending' = BlankQuery /\ output'.code \in {"WIKI", "GRAPH"}
ViewReadsActualSources == [][ViewReleased =>
    /\ output'.gen = GenerationId(active) /\ active # 0 /\ Enabled /\ Known /\ pending.stamp = Stamp
    /\ generations[active].release = PhysicalRelease /\ Live(pending.caller, generations[active].readLedger)
    /\ pending.method = "wiki-page" => WikiCursorValid(pending)]_vars
FreshCompatibleRead == world = "hot-config" /\ pending.method \in {"wiki", "graph"} /\ pending' = BlankQuery
    /\ pending.gen = active /\ active # 0 /\ pending.anchor = A /\ pending.requested \in {0, GenerationId(active)}
    /\ pending.stamp = Stamp /\ generations[active].config # Config
CompatibleViewRemainsReadable == [][FreshCompatibleRead =>
    output'.code = (IF pending.method = "wiki" THEN "WIKI" ELSE "GRAPH")]_vars
ViewSelectionSafe == [][ViewReleased =>
    /\ AnchorMatches(pending.anchor)
    /\ pending.requested \in {0, output'.gen}]_vars
WikiRequestSafe == [][(pending.method = "wiki-page" /\ pending' = BlankQuery /\ pending.section # 0) =>
    output'.code = "INVALID_ARGUMENT"]_vars
(* Independent reachability oracle on this four-node fixture: every non-seed
   node must have a path from the chosen root through visible evidence, not just
   be visible in isolation. Check the actual returned edges separately. *)
Neighbors(ns, predicates) == {Graph[e].dst : e \in {i \in Edges : Graph[i].src \in ns /\
                                                EdgeVisible(Graph[i], predicates)}}
GraphTraversalSafe == [][(ViewReleased /\ output'.code = "GRAPH") =>
    LET nodes == Items(output'.nodes)
        one == IF NodeVisible(pending.node) THEN {pending.node} ELSE {}
        two == one \cup Neighbors(one, pending.predicates)
        three == two \cup Neighbors(two, pending.predicates)
        reachable == CASE pending.hops = 1 -> two [] pending.hops = 2 -> three
                          [] OTHER -> three \cup Neighbors(three, pending.predicates)
    IN /\ Len(output'.nodes) <= pending.limit /\ Len(output'.edges) <= 3
       /\ Bytes(output'.nodes, NodeBytes) + Bytes(output'.edges, EdgeBytes) <= pending.budget
       /\ LET visible == IF pending.node = 0 THEN {n \in Nodes : NodeVisible(n)} ELSE reachable
              frontier == CASE pending.node = 0 -> {} [] pending.hops = 1 -> one
                            [] pending.hops = 2 -> two [] OTHER -> three
              eligible == {i \in Edges : Graph[i].src \in frontier /\ EdgeVisible(Graph[i], pending.predicates)
                                         /\ Graph[i].dst \in visible}
          IN output'.partial = (nodes # visible \/ Items(output'.edges) # eligible)
       /\ Cardinality(nodes) = Len(output'.nodes)
       /\ \A n \in nodes : NodeVisible(n)
       /\ IF pending.node = 0 THEN output'.edges = <<>> ELSE nodes \subseteq reachable
       /\ \A i \in Items(output'.edges) :
            /\ i \in Edges /\ EdgeVisible(Graph[i], pending.predicates)
            /\ {Graph[i].src, Graph[i].dst} \subseteq nodes]_vars

NoManualBeforeFailedNew == [][~(Target = "wiki" /\ ViewReleased /\ output'.code = "WIKI" /\ active = 1 /\
    generations[1].kind = "manual" /\ latest = 2 /\ generations[2].kind = "compile" /\
    generations[2].status = "failed")]_vars
NoGeneratedWiki == [][~(ViewReleased /\ output'.code = "WIKI" /\ generations[active].kind = "auto" /\
    generations[active].manifest = {A, B} /\ output'.sections = <<"intro">>)]_vars
NoUnquotedSourceDenied == [][~(Target = "wiki" /\ pending.method = "wiki" /\ pending' = BlankQuery /\
    active # 0 /\ generations[active].kind # "manual" /\ generations[active].manifest = {A, B} /\ world = "reader-denied" /\
    output'.code = "NO_VIEW" /\ pending.stamp = Stamp)]_vars
NoWikiContinuation == [][~(ViewReleased /\ pending.method = "wiki-page" /\ output'.sections = <<"details">>)]_vars
WikiContinuing == pending.method = "wiki-page" /\ pending' = BlankQuery
NoStaleWikiContinuation == [][~(WikiContinuing /\ active > pending.gen /\ output'.code = "ABORTED")]_vars
NoWrongWikiCaller == [][~(WikiContinuing /\ pending.caller = "editor" /\ output'.code = "ABORTED")]_vars
NoWrongWikiDelegation == [][~(WikiContinuing /\ pending.delegation = "delegated" /\ output'.code = "ABORTED")]_vars
NoWrongWikiQuery == [][~(WikiContinuing /\ pending.requested # 0 /\ pending.requested # GenerationId(pending.gen) /\
    output'.code = "ABORTED")]_vars
NoWrongWikiAnchor == [][~(WikiContinuing /\ pending.anchor = F /\ output'.code = "ABORTED")]_vars
NoExpiredWikiContinuation == [][~(WikiContinuing /\ world = "expired" /\ output'.code = "ABORTED")]_vars
NoEpochWikiContinuation == [][~(WikiContinuing /\ world = "policy" /\ pending.stamp = Stamp /\
    output'.code = "ABORTED")]_vars
NoWikiSectionAndCursor == [][~(WikiContinuing /\ pending.section = 2 /\ output'.code = "INVALID_ARGUMENT")]_vars
FreshDenied(method) == pending.method = method /\ pending' = BlankQuery /\ output'.code = "NO_VIEW" /\ active # 0
NoCompatibleWikiDelivery == [][~(FreshCompatibleRead /\ output'.code = "WIKI" /\
    generations[active].kind = "manual")]_vars
NoCompatibleGraphDelivery == [][~(FreshCompatibleRead /\ output'.code = "GRAPH" /\
    generations[active].kind = "manual")]_vars
NoRetiredWikiListedObsolete == [][~(world = "cutover" /\ active = 1 /\
    ObserveGenerations("editor", "wiki", FALSE) /\ output'.ids = <<2>> /\ output'.states = <<"GEN_OBSOLETE">>)]_vars
NoRetiredWikiDenied == [][~(FreshDenied("wiki") /\ world = "cutover" /\ pending.gen = active /\
    generations[active].release # PhysicalRelease /\ pending.stamp = Stamp /\ pending.anchor = A)]_vars
NoOldFreshWiki == [][~(FreshDenied("wiki") /\ world = "initial" /\ active = 2 /\
    pending.requested = 2 /\ pending.anchor = A)]_vars
NoOldFreshGraph == [][~(FreshDenied("graph") /\ world = "initial" /\ active = 2 /\
    pending.requested = 2 /\ pending.anchor = A)]_vars
ExplicitCurrentView == ViewReleased /\ active = 2 /\ pending.requested = 4 /\ output'.gen = 4
NoExplicitCurrentWiki == [][~(ExplicitCurrentView /\ pending.method = "wiki")]_vars
NoExplicitCurrentGraph == [][~(ExplicitCurrentView /\ pending.method = "graph")]_vars
NoMismatchedFreshWiki == [][~(FreshDenied("wiki") /\ pending.anchor = <<"anchor", 2>>)]_vars
NoMismatchedFreshGraph == [][~(FreshDenied("graph") /\ pending.anchor = F)]_vars
NoVisibleTraversal == [][~(ViewReleased /\ pending.hops = 2 /\ output'.code = "GRAPH" /\ output'.nodes = <<1, 2, 4, 3>> /\
    output'.edges = <<1, 4, 2>> /\ generations[active].kind = "manual")]_vars
NoHiddenBridgePruned == [][~(ViewReleased /\ output'.code = "GRAPH" /\ pending.node = 1 /\ pending.limit = 4 /\
    world = "hidden-item" /\ output'.nodes = <<1, 4>> /\ output'.edges = <<4>> /\ ~output'.partial)]_vars
NoHiddenEdgePruned == [][~(ViewReleased /\ output'.code = "GRAPH" /\ pending.node = 1 /\ pending.limit = 4 /\
    world = "hidden-edge" /\ output'.nodes = <<1, 2, 4>> /\ output'.edges = <<1, 4>> /\ ~output'.partial)]_vars
NoActiveIndexListed == [][~(Target = "index" /\ output' # output /\ output'.code = "GENERATIONS" /\
    output'.seqs = <<active>> /\ output'.sources = <<{A}>> /\ output'.states = <<"GEN_ACTIVE">>)]_vars
NoManualWithoutModel == [][~(world = "model-off" /\ ViewReleased /\ generations[active].kind = "manual" /\
                             generations[active].manifest = {A, B})]_vars
NoWithdrawDuringRead == [][~(pending.method = "wiki" /\ pending' = BlankQuery /\ active # 0 /\
    generations[active].kind # "manual" /\ B \in generations[active].readLedger /\
    world = "withdraw" /\ pending.stamp # Stamp /\ output'.code = "NO_VIEW")]_vars
NoReplacementBlocksActivation == [][~(world = "replace" /\ latest # 0 /\ active = 0 /\
    generations[latest].status = "ready" /\ generations[latest].lease = generations[latest].leaseEpoch /\
    B \in generations[latest].readLedger /\ ~ENABLED Activate(latest))]_vars
NoGraphBudget == [][~(ViewReleased /\ pending.method = "graph" /\ pending.node = 1 /\
    pending.limit = 2 /\ output'.nodes = <<1, 2>> /\ output'.edges = <<1>> /\ output'.partial)]_vars
NoGraphCycleEdgeCap == [][~(ViewReleased /\ pending.method = "graph" /\ pending.hops = 3 /\
    output'.nodes = <<1, 2, 4, 3>> /\ output'.edges = <<1, 4, 2>> /\ output'.partial)]_vars
NoGraphBytes == [][~(ViewReleased /\ pending.method = "graph" /\ pending.budget = 16 /\
    output'.nodes = <<1, 2, 4, 3>> /\ output'.edges = <<1>> /\ output'.partial)]_vars
NoGraphNodeBytes == [][~(ViewReleased /\ pending.method = "graph" /\ pending.budget = 10 /\
    output'.nodes = <<1, 2, 4>> /\ output'.edges = <<>> /\ output'.partial)]_vars
NoReadyPublicBuilding == [][~(generations[1].status = "ready" /\ ObserveGenerations("editor", "wiki", FALSE) /\
    output'.ids = <<2>> /\ output'.states = <<"GEN_BUILDING">>)]_vars
NoAllTargetTie == [][~(world = "revoked" /\ ObserveGenerations("editor", "all", FALSE) /\
    output'.ids = <<1>> /\ output'.seqs = <<1>> /\ output'.nextPage)]_vars
NoAuthorizedNextPage == [][~(world = "revoked" /\ ObserveGenerations("editor", "all", TRUE) /\
    output'.ids = <<2>> /\ output'.seqs = <<1>> /\ ~output'.nextPage)]_vars
NoOptionalTargetFilter == [][~(world = "initial" /\ ObserveGenerations("editor", "wiki", FALSE) /\
    output'.ids = <<2>> /\ ~output'.nextPage)]_vars
NoHiddenOnlyPage == [][~(world = "revoked" /\ ObserveGenerations("editor", "graph", FALSE) /\
    output'.code = "GENERATIONS" /\ output'.ids = <<>> /\ ~output'.nextPage)]_vars
NoListWithoutPublish == [][~(ObserveGenerations("reader", "all", FALSE) /\ output'.code = "REJECTED")]_vars
NoListWrongFilter == [][~(listCursor # BlankTicket /\ ObserveGenerations("editor", "wiki", TRUE) /\
    listCursor.binding[5] = "all" /\ output'.code = "ABORTED")]_vars
NoListPolicyChange == [][~(world = "revoked" /\ listCursor # BlankTicket /\ listCursor.binding[6][2] = 1 /\
    ObserveGenerations("editor", "all", TRUE) /\ output'.code = "ABORTED")]_vars
=============================================================================
