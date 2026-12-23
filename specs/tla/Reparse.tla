------------------------------- MODULE Reparse ---------------------------------
EXTENDS Naturals, Sequences, TLC

CONSTANTS Fault, Mode
VARIABLES doc, candidate, quarantine, source, plan, failure, audit, reader
vars == <<doc, candidate, quarantine, source, plan, failure, audit, reader>>
P == INSTANCE ReadPaging

\* One document, one explicit REPARSE_HISTORY request, one mutable candidate.
\* The query scenario also supplies three immutable siblings from that job.
\* A published revision, independently edited draft, and isolated body are
\* distinct values; no Publish action is owned by this protocol.
None == "none"
NoDetail == [denied |-> TRUE]
NoContinuation == [absent |-> TRUE]
Job == "history-job"
Document == "doc"
CandidateId == "candidate-a"
EmptyCandidate == [state |-> "ABSENT", version |-> 0, head |-> 0, base |-> 0,
                   cfg |-> 0, digest |-> None, epoch |-> 0, draft |-> 0]
Deps == {"source", "transitive-source"}
Proofs == Deps \cup {"write", "attachment"}
OriginalBody == "published-original"
ParsedBody == "parsed-original"
IndependentBody == "manual-draft"
NoDraft == [revision |-> 0, body |-> None]
OriginalAvailable == source.original = "exact"
CanReadInputs == source.attachmentRead /\ Deps \subseteq source.dependenciesRead
CanReview == source.write /\ CanReadInputs
RunEnabled == plan.requested = "REPARSE_HISTORY" /\ plan.backfillHistory
Phase == candidate.state
CurrentInput == OriginalAvailable /\ candidate.digest = source.original /\ candidate.epoch = source.epoch
PreparedInputs == Phase = "PENDING" /\ candidate.cfg = plan.target /\ candidate.base = doc.published
    /\ CurrentInput /\ CanReadInputs
Publication == [revision |-> doc.published, body |-> doc.body]
PublicViews == [text |-> Publication, wiki |-> Publication, graph |-> Publication,
                memoryInputs |-> Publication]
Revisions == {1, 2, 3}

Init ==
    /\ doc = [head |-> 1, published |-> 1, body |-> OriginalBody, draft |-> NoDraft]
    /\ candidate = EmptyCandidate
    /\ quarantine = None
    /\ source = [original |-> "exact", write |-> TRUE, attachmentRead |-> TRUE,
                 dependenciesRead |-> Deps, peerProofs |-> Proofs, epoch |-> 1]
    /\ plan = [requested |-> None, backfillHistory |-> FALSE, target |-> 2, active |-> 1,
               status |-> "IDLE"]
    /\ failure = None /\ audit = <<>>
    /\ reader = [step |-> "idle", tick |-> 0]

RequestHistory(include) ==
    /\ plan.status = "IDLE"
    /\ plan' = [plan EXCEPT !.requested = IF include THEN "REPARSE_HISTORY" ELSE None,
                             !.backfillHistory = include, !.status = "BUILDING"]
    /\ UNCHANGED <<doc, candidate, quarantine, source, failure, audit>>

LoseOriginal(reason) ==
    /\ source.original = "exact" /\ reason \in {"MISSING_ORIGINAL", "DIGEST_MISMATCH"}
    /\ source' = [source EXCEPT !.original = reason]
    /\ UNCHANGED <<doc, candidate, quarantine, plan, failure, audit>>

Revoke(which) ==
    /\ source.epoch = 1
    /\ source' = CASE which = "write" -> [source EXCEPT !.write = FALSE, !.epoch = 2]
                    [] which = "attachment" -> [source EXCEPT !.attachmentRead = FALSE, !.epoch = 2]
                    [] OTHER -> [source EXCEPT !.dependenciesRead = @ \ {"transitive-source"}, !.epoch = 2]
    /\ UNCHANGED <<doc, candidate, quarantine, plan, failure, audit>>

BuildCandidate ==
    /\ RunEnabled /\ plan.status = "BUILDING" /\ Phase = "ABSENT" /\ failure = None
    /\ CanReadInputs
    /\ OriginalAvailable \/ Fault = "plaintext-fallback"
    /\ quarantine' = IF OriginalAvailable THEN ParsedBody ELSE doc.body
    /\ candidate' = [state |-> "PENDING", version |-> 1, head |-> doc.head, base |-> doc.published,
                       cfg |-> plan.target, digest |-> source.original, epoch |-> source.epoch,
                       draft |-> 0]
    /\ UNCHANGED <<doc, source, plan, failure, audit>>

RecordInputFailure ==
    /\ RunEnabled /\ plan.status = "BUILDING" /\ failure = None
    /\ \/ /\ Phase = "ABSENT" /\ (~OriginalAvailable \/ ~CanReadInputs)
       \/ /\ Phase = "PENDING" /\ ~PreparedInputs
    /\ failure' = CASE ~OriginalAvailable -> source.original
                     [] ~CanReadInputs -> "SOURCE_FORBIDDEN"
                     [] OTHER -> "SOURCE_STALE"
    /\ plan' = [plan EXCEPT !.status = "FAILED"]
    /\ candidate' = EmptyCandidate /\ quarantine' = None
    /\ UNCHANGED <<doc, source, audit>>

ActivateConfig ==
    /\ plan.status = "BUILDING" /\ failure = None
    /\ ~RunEnabled \/ PreparedInputs \/ (Fault = "activate-stale-reparse" /\ Phase = "PENDING")
    /\ plan' = [plan EXCEPT !.active = plan.target, !.status = "SUCCEEDED"]
    /\ UNCHANGED <<doc, candidate, quarantine, source, failure, audit>>

Cancel ==
    /\ plan.status = "BUILDING"
    /\ plan' = [plan EXCEPT !.status = "CANCELLED"]
    /\ UNCHANGED <<doc, candidate, quarantine, source, failure, audit>>

SupersedeConfig ==
    /\ plan.active = plan.target
    /\ plan' = [plan EXCEPT !.active = 3]
    /\ UNCHANGED <<doc, candidate, quarantine, source, failure, audit>>

WriteIndependentDraft ==
    /\ source.write /\ doc.draft = NoDraft /\ doc.head < 3
    /\ doc' = [doc EXCEPT !.head = @ + 1, !.draft = [revision |-> doc.head + 1,
                                                     body |-> IndependentBody]]
    /\ UNCHANGED <<candidate, quarantine, source, plan, failure, audit>>

\* A separately published change is represented as a replacement of published
\* head and not as a promotion from this candidate or its resulting draft.
ReplacePublication ==
    /\ source.write /\ doc.published = 1 /\ doc.head < 3
    /\ doc' = [doc EXCEPT !.head = @ + 1, !.published = 2, !.body = "other-publication"]
    /\ UNCHANGED <<candidate, quarantine, source, plan, failure, audit>>

Identity(jobId, id) == jobId = Job /\ id = CandidateId
CurrentPlan == plan.status = "SUCCEEDED" /\ plan.active = candidate.cfg
CurrentHead == doc.head = candidate.head /\ doc.published = candidate.base
Reviewable == Phase = "PENDING" /\ CurrentPlan /\ CurrentHead /\ CurrentInput /\ CanReview
Summary == [id |-> CandidateId, job |-> Job, document |-> Document, kb |-> "kb",
            version |-> candidate.version, head |-> candidate.head, base |-> candidate.base,
            cfg |-> candidate.cfg, state |-> Phase, draft |-> candidate.draft, created |-> 3]
PeerSummary(id, document, created) == [id |-> id, job |-> Job, document |-> document, kb |-> "kb",
    version |-> 1, head |-> 1, base |-> 1, cfg |-> plan.target, state |-> "PENDING", draft |-> 0,
    created |-> created]
PeerB == PeerSummary("candidate-b", "doc-b", 1)
PeerC == PeerSummary("candidate-c", "doc-c", 1)
PeerD == [PeerSummary("candidate-d", "doc-d", 2) EXCEPT !.state = "SKIPPED", !.version = 2]
Candidates == IF Phase = "ABSENT" THEN <<>> ELSE <<Summary, PeerC, PeerD, PeerB>>
\* Explicit lexical rank of the finite candidate IDs; the storage order is not
\* the required key order, even among the two equal timestamps.
IdOrder(id) == CASE id = CandidateId -> 1 [] id = "candidate-b" -> 2 [] id = "candidate-c" -> 3 [] OTHER -> 4
Earlier(x, y) == x.created < y.created \/
    (x.created = y.created /\ IF Fault = "reparse-wrong-order" THEN IdOrder(x.id) > IdOrder(y.id)
                              ELSE IdOrder(x.id) < IdOrder(y.id))
CanList(row) == CASE row.id = CandidateId -> CanReview /\ OriginalAvailable
                 [] row = PeerC -> Proofs \subseteq source.peerProofs
                 [] OTHER -> TRUE
Visible(row) == CanList(row) \/
    (Fault = "reparse-incomplete-proof" /\ row = PeerC /\ Proofs \ {"transitive-source"} \subseteq source.peerProofs)
Detail == [candidate |-> Summary, body |-> quarantine]
GetReparseCandidate(jobId, id) ==
    IF Identity(jobId, id) /\ Reviewable THEN Detail ELSE NoDetail

ResolveReparseCandidate(jobId, id, version, expectedHead, decision) ==
    /\ Identity(jobId, id) /\ Phase = "PENDING" /\ version = candidate.version /\ CanReview
    /\ CASE decision = "SKIP" ->
                /\ plan.status = "SUCCEEDED" \/ Fault = "skip-building"
                /\ expectedHead = 0
                /\ candidate' = [candidate EXCEPT !.state = "SKIPPED", !.version = @ + 1]
                /\ UNCHANGED doc
          [] decision = "CREATE_DRAFT" ->
                /\ CurrentPlan /\ CurrentInput /\ doc.draft = NoDraft /\ doc.head < 3
                /\ expectedHead = doc.head
                /\ CurrentHead \/ Fault = "stale-reparse"
                /\ doc' = [doc EXCEPT !.head = @ + 1, !.draft = [revision |-> doc.head + 1,
                                                                 body |-> quarantine]]
                /\ candidate' = [candidate EXCEPT !.state = "DRAFTED", !.version = @ + 1,
                                                   !.draft = doc.head + 1]
          [] OTHER -> FALSE
    /\ quarantine' = None
    /\ audit' = Append(audit, [decision |-> decision, version |-> version, expectedHead |-> expectedHead])
    /\ UNCHANGED <<source, plan, failure>>

Lifecycle ==
    \/ (\E include \in BOOLEAN : RequestHistory(include))
    \/ (\E reason \in {"MISSING_ORIGINAL", "DIGEST_MISMATCH"} : LoseOriginal(reason))
    \/ (\E which \in {"write", "attachment", "dependencies"} : Revoke(which))
    \/ BuildCandidate \/ RecordInputFailure \/ ActivateConfig \/ Cancel \/ SupersedeConfig
    \/ WriteIndependentDraft \/ ReplacePublication
    \/ (\E version \in {0, candidate.version}, expectedHead \in {0, doc.head, candidate.head},
           decision \in {"CREATE_DRAFT", "SKIP"} :
        ResolveReparseCandidate(Job, CandidateId, version, expectedHead, decision))

\* The pager receives current visible ordered summaries, not stored body rows.
\* A trusted read adapter supplies identity/scope, committed versions/epoch, an
\* atomic release snapshot, and encoded bytes after envelope and cursor reserve.
\* Equal costs stand for this synthetic summary fixture, not protobuf sizing.
Direct == <<"reviewer", "direct">>
Delegated == <<"reviewer", "delegated">>
Binding(jobId, state, context) == [method |-> "ListReparseCandidates", job |-> jobId, kb |-> "kb",
    state |-> state, context |-> context, plan |-> plan.active, head |-> doc.head,
    version |-> candidate.version, epoch |-> source.epoch, original |-> source.original]
Budget == 3
Cost == 1
SummaryFields == {"id", "job", "document", "kb", "version", "head", "base", "cfg", "state", "draft", "created"}
ListReparseCandidates(jobId, state, context, cursor, limit) ==
    LET binding == Binding(jobId, state, context)
    IN IF jobId # Job \/ context[1] # "reviewer" \/
          (cursor # NoContinuation /\ ~P!PageCursorValid(cursor,
              IF Fault = "reparse-stale-cursor" THEN [binding EXCEPT !.epoch = cursor.binding.epoch] ELSE binding,
              reader.tick))
       THEN NoDetail ELSE
       LET rows == SortSeq(SelectSeq(Candidates, LAMBDA row : Visible(row) /\ state \in {None, row.state}), Earlier)
           after == IF cursor = NoContinuation THEN 0 ELSE cursor.after
           page == P!PageSlice(rows, [i \in 1..Len(rows) |-> Cost], after, limit, Budget)
       IN IF page.oversized THEN NoDetail ELSE [items |->
            IF Fault = "reparse-summary-body" THEN [i \in 1..Len(page.items) |->
                page.items[i] @@ [body |-> quarantine]] ELSE page.items, next |-> IF page.more THEN
                P!PageCursor(binding, page.nextAfter, reader.tick + 1) ELSE NoContinuation]

Page(step, jobId, state, context, cursor, limit) ==
    /\ reader' = [step |-> step, tick |-> reader.tick, kind |-> "page",
                  job |-> jobId, filter |-> state, context |-> context, cursor |-> cursor, limit |-> limit,
                  reply |-> ListReparseCandidates(jobId, state, context, cursor, limit)]
    /\ UNCHANGED <<doc, candidate, quarantine, source, plan, failure, audit>>

FirstPage(state, limit) ==
    /\ reader.step = "idle" /\ Phase # "ABSENT" /\ plan.status = "SUCCEEDED"
    /\ Page("first", Job, state, Direct, NoContinuation, limit)

NextPage(change) ==
    /\ reader.step = "first" /\ reader.reply.next # NoContinuation
    /\ Page("next", IF change = "job" THEN "other-job" ELSE Job,
           IF change = "filter" THEN "SKIPPED" ELSE reader.filter,
           IF change = "scope" THEN Delegated ELSE Direct, reader.reply.next, 3)

Refresh ==
    /\ reader.step = "next" /\ reader.reply = NoDetail
    /\ LET binding == Binding(reader.job, reader.filter, reader.context)
           old == reader.cursor.binding
       IN /\ old.epoch # binding.epoch /\ reader.tick < reader.cursor.expiresAt
          /\ old = [binding EXCEPT !.epoch = old.epoch]
    /\ Page("fresh", Job, None, Direct, NoContinuation, 3)

ReadDetail ==
    /\ reader.step = "idle" /\ Phase = "PENDING" /\ plan.status = "SUCCEEDED"
    /\ reader' = [step |-> "detail", tick |-> reader.tick, kind |-> "detail",
                  reply |-> IF Fault = "reparse-expired-body" /\ CanReview THEN Detail
                            ELSE GetReparseCandidate(Job, CandidateId)]
    /\ UNCHANGED <<doc, candidate, quarantine, source, plan, failure, audit>>

ExpireCursor ==
    /\ reader.step = "first" /\ reader.reply.next # NoContinuation /\ reader.tick = 0
    /\ reader' = [reader EXCEPT !.tick = 1]
    /\ UNCHANGED <<doc, candidate, quarantine, source, plan, failure, audit>>

RevokePeer(which) ==
    /\ reader.step \in {"idle", "first"} /\ plan.status = "SUCCEEDED" /\ source.epoch = 1
    /\ source' = [source EXCEPT !.peerProofs = @ \ {which}, !.epoch = 2]
    /\ UNCHANGED <<doc, candidate, quarantine, plan, failure, audit, reader>>

QueryActions ==
    \/ RevokePeer("write") \/ RevokePeer("attachment") \/ RevokePeer("transitive-source")
    \/ (\E state \in {None, "PENDING", "SKIPPED"}, limit \in {1, 4} : FirstPage(state, limit))
    \/ (\E change \in {"none", "filter", "scope", "job"} : NextPage(change))
    \/ Refresh \/ ReadDetail \/ ExpireCursor

\* Query runs build and activate through the real lifecycle. Only changes relevant
\* to a pending read are interleaved here; Lifecycle still checks all writes.
QueryEnvironment ==
    /\ reader.step \in {"idle", "first"}
    /\ UNCHANGED reader
    /\ RequestHistory(TRUE) \/ BuildCandidate \/ ActivateConfig
       \/ (plan.status = "SUCCEEDED" /\ (
            (Phase = "PENDING" /\ CurrentHead /\ ReplacePublication)
            \/ (\E which \in {"write", "attachment", "dependencies"} : Revoke(which))))

Next == IF Mode = "Queries" THEN QueryEnvironment \/ QueryActions ELSE Lifecycle /\ UNCHANGED reader
Spec == Init /\ [][Next]_vars
\* No fairness or availability promise. Library views project the publication,
\* not candidate storage or draft pointers.

CandidateFromExactOriginal ==
    /\ (Phase = "PENDING") = (quarantine # None)
    /\ (Phase # "ABSENT" => (RunEnabled /\ candidate.digest = "exact"))

MissingOriginalBlocks == failure # None => (Phase = "ABSENT" /\ plan.status = "FAILED"
                                           /\ plan.active # plan.target)
ReviewUsesCurrentInputs ==
    IF GetReparseCandidate(Job, CandidateId) = NoDetail THEN TRUE ELSE
    /\ CanReview /\ CurrentPlan /\ CurrentHead /\ CurrentInput
    /\ Phase = "PENDING" /\ GetReparseCandidate(Job, CandidateId).body = ParsedBody

CandidateNeverPublished ==
    /\ \A view \in DOMAIN PublicViews : PublicViews[view].body # ParsedBody
    /\ (Phase = "DRAFTED" => candidate.draft \in Revisions)

ActivationUsesRequiredInputs == [][(plan.active' = plan.target /\ plan.active # plan.target /\ RunEnabled) =>
    /\ Phase = "PENDING" /\ OriginalAvailable /\ CanReadInputs
    /\ candidate.cfg = plan.target /\ candidate.base = doc.published
    /\ candidate.digest = source.original /\ candidate.epoch = source.epoch]_vars

ReviewedDraftOnly == [][(candidate'.state = "DRAFTED" /\ Phase # "DRAFTED") =>
    (Phase = "PENDING" /\ CanReview /\ CurrentInput /\ CurrentPlan
     /\ CurrentHead /\ doc.draft = NoDraft /\ Publication' = Publication
     /\ doc'.head = doc.head + 1 /\ doc'.draft.body = ParsedBody /\ doc'.draft.revision = candidate'.draft
     /\ candidate'.version = candidate.version + 1 /\ failure' = failure /\ plan' = plan
     /\ Len(audit') = Len(audit) + 1 /\ audit'[Len(audit')].version = candidate.version
     /\ audit'[Len(audit')].expectedHead = doc.head)]_vars

SkipOnlyCandidate == [][(candidate'.state = "SKIPPED" /\ Phase # "SKIPPED") =>
    (Phase = "PENDING" /\ plan.status = "SUCCEEDED" /\ CanReview /\ doc' = doc /\ failure' = failure /\ plan' = plan
     /\ quarantine' = None /\ candidate'.version = candidate.version + 1
     /\ audit'[Len(audit')].expectedHead = 0)]_vars

ExpectedReparseRows(state) ==
    SelectSeq(<<PeerB, PeerC, PeerD, Summary>>, LAMBDA r : CanList(r) /\ state \in {None, r.state})

ReparseListDelivery == [][(reader'.step # reader.step /\ reader'.kind = "page") =>
    LET q == reader'
        c == q.cursor
        valid == q.job = Job /\ q.context[1] = "reviewer" /\
                 (c = NoContinuation \/ (c.binding = Binding(q.job, q.filter, q.context) /\ reader.tick < c.expiresAt))
    IN IF ~valid THEN q.reply = NoDetail ELSE
       LET rows == ExpectedReparseRows(q.filter)
           after == IF c = NoContinuation THEN 0 ELSE c.after
           remaining == Len(rows) - after
           count == IF q.limit < remaining THEN q.limit ELSE remaining
           stop == after + (IF count < Budget THEN count ELSE Budget)
       IN /\ q.reply # NoDetail /\ q.reply.items = SubSeq(rows, after + 1, stop)
          /\ \A i \in 1..Len(q.reply.items) : DOMAIN q.reply.items[i] = SummaryFields
          /\ IF stop < Len(rows) THEN q.reply.next # NoContinuation /\ q.reply.next.after = stop
                /\ q.reply.next.binding = Binding(q.job, q.filter, q.context)
             ELSE q.reply.next = NoContinuation]_vars

ReparseDetailDelivery == [][(reader.step # "detail" /\ reader'.step = "detail") =>
    IF Reviewable THEN reader'.reply = [candidate |-> Summary, body |-> ParsedBody]
    ELSE reader'.reply = NoDetail]_vars

NoOrderedCandidatePage == [](~(reader.step = "first" /\ reader.reply # NoDetail
    /\ Len(reader.reply.items) = 3 /\ [i \in 1..3 |-> reader.reply.items[i].id] =
           <<"candidate-b", "candidate-c", "candidate-d">> /\ reader.reply.next # NoContinuation))
NoCandidateNextPage == [](~(reader.step = "next" /\ reader.reply # NoDetail
    /\ [i \in 1..Len(reader.reply.items) |-> reader.reply.items[i].id] =
       <<"candidate-c", "candidate-d", CandidateId>> /\ reader.reply.next = NoContinuation))
NoRevokedPeerRefresh == [](~(reader.step = "fresh" /\ source.peerProofs = Proofs \ {"transitive-source"}
    /\ reader.cursor = NoContinuation /\ reader.reply # NoDetail
    /\ [i \in 1..Len(reader.reply.items) |-> reader.reply.items[i].id] =
       <<"candidate-b", "candidate-d", CandidateId>> /\ reader.reply.next = NoContinuation))
NoExpiredCandidateCursor == [](~(reader.step = "next" /\ reader.reply = NoDetail
    /\ reader.cursor.binding = Binding(reader.job, reader.filter, reader.context)
    /\ reader.tick >= reader.cursor.expiresAt))
NoCandidateScopeChange == [](~(reader.step = "next" /\ reader.reply = NoDetail /\ reader.context = Delegated))
NoFilteredCandidatePage == [](~(reader.step = "first" /\ reader.filter = "SKIPPED"
    /\ reader.reply # NoDetail /\ reader.reply.items = <<PeerD>> /\ reader.reply.next = NoContinuation))
NoDeliveredCandidateDetail == [](~(reader.step = "detail" /\ reader.reply # NoDetail
    /\ reader.reply.body = ParsedBody))
NoExpiredCandidateDetail == [](~(reader.step = "detail" /\ reader.reply = NoDetail
    /\ CurrentPlan /\ CurrentInput /\ CanReview /\ doc.published # candidate.base))
NoRevokedCandidateDetail == [](~(reader.step = "detail" /\ reader.reply = NoDetail
    /\ CurrentPlan /\ CurrentHead /\ "transitive-source" \notin source.dependenciesRead))

NoDraftedCandidate == [](~(Phase = "DRAFTED" /\ doc.draft.body = ParsedBody /\ doc.body = OriginalBody))
NoMissingOriginalFailure == [](~(failure = "MISSING_ORIGINAL" /\ plan.status = "FAILED"))
NoCandidateDetail == [](GetReparseCandidate(Job, CandidateId) = NoDetail)
NoSkippedCandidate == [](~(Phase = "SKIPPED" /\ quarantine = None /\ failure = None /\ plan.status = "SUCCEEDED"))
NoBuildingSkipBlocked == [](~(Phase = "PENDING" /\ plan.status = "BUILDING" /\ CanReview /\
    ~ENABLED ResolveReparseCandidate(Job, CandidateId, candidate.version, 0, "SKIP") /\
    ENABLED ActivateConfig))
PendingInputFailure == Phase = "PENDING" /\ plan.status = "BUILDING" /\ plan'.status = "FAILED"
    /\ plan'.active = plan.active /\ quarantine' = None /\ doc' = doc
NoRevokedPreparedInputFailure == [][~(PendingInputFailure /\ OriginalAvailable /\
    "transitive-source" \notin source.dependenciesRead /\ failure' = "SOURCE_FORBIDDEN" /\
    ~ENABLED ActivateConfig)]_vars
NoCorruptPreparedInputFailure == [][~(PendingInputFailure /\ CanReadInputs /\
    source.original = "DIGEST_MISMATCH" /\ failure' = "DIGEST_MISMATCH" /\ ~ENABLED ActivateConfig)]_vars
=============================================================================
