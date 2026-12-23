--------------------------- MODULE Publication ---------------------------
EXTENDS Naturals, Sequences

CONSTANTS MaxRevisions, MaxFence, MaxEpoch, RequestIds, Fault
ASSUME /\ MaxRevisions \in Nat /\ MaxRevisions > 0
       /\ MaxFence \in Nat /\ MaxFence > 0
       /\ MaxEpoch \in Nat
       /\ RequestIds \subseteq Nat \ {0} /\ RequestIds # {}
       /\ Fault \in {"none", "omit-receipt", "reuse-key", "stale-cas",
                     "stale-source", "stale-auth", "unknown-auth", "stale-fence",
                     "block-withdraw", "publish-overflow", "invalid-span", "omit-cleanup", "stale-publication-proof"}

VARIABLES doc, deltas, audits, receipts, jobs, cleanup, indexed, gate, pending, reply
\* The observation in reply never affects which transition is enabled next.
ProtocolState == <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate, pending>>
vars == <<ProtocolState, reply>>

Revisions == 1..MaxRevisions
RevisionOrNone == 0..MaxRevisions
SequenceOrNone == 0..(2 * MaxRevisions)
Versions == 0..(3 * MaxRevisions)
Fences == 0..MaxFence
Mutations == {"Publish", "Withdraw"}
Reads == {"GetDocument", "Search", "GetEvidence"}
Keys == Mutations \X RequestIds
JobPhases == {"Absent", "Queued", "Running", "Expired", "Done", "Retired"}
Proofs == {"Pending", "Allow", "Deny", "Unknown"}

\* Both synthetic revisions have nine three-byte characters. Offset 1 splits a character.
ByteBoundaries == {3 * i : i \in 0..9}
ChunkSpan == <<0, 27>>
EvidenceSpans == {ChunkSpan, <<3, 9>>, <<0, 1>>, <<27, 28>>, <<9, 9>>}
Spans == EvidenceSpans \cup {<<>>}
ValidRange(span) == IF Len(span) = 2
    THEN /\ span[1] \in ByteBoundaries /\ span[2] \in ByteBoundaries /\ span[1] < span[2]
    ELSE FALSE

Command(kind, id, expected, r) ==
    [kind |-> kind, id |-> id, expected |-> expected, revision |-> r]
CommandType == [kind : Mutations, id : RequestIds, expected : Versions, revision : Revisions]
NoCommand == Command("None", 0, 0, 0)
Key(c) == <<c.kind, c.id>>

Job(phase, f) == [phase |-> phase, fence |-> f]
Artifact(r, f) == [revision |-> r, fence |-> f]
NoArtifact == Artifact(0, 0)
Snapshot(kind, r, f, span, source, epoch) ==
    [kind |-> kind, revision |-> r, fence |-> f, span |-> span,
     publishedAtStart |-> source, epoch |-> epoch, proof |-> "Pending"]
NoRead == Snapshot("None", 0, 0, <<>>, 0, 0)
Response(kind, code, request, seq, artifact, span) ==
    [kind |-> kind, code |-> code, request |-> request, seq |-> seq,
     cleanupJob |-> 0, artifact |-> artifact, span |-> span]
NoReply == Response("None", "None", NoCommand, 0, NoArtifact, <<>>)
WriteReply(c, code, seq) == [Response(c.kind, code, c, seq, NoArtifact, <<>>) EXCEPT
    !.cleanupJob = IF c.kind = "Withdraw" THEN seq ELSE 0]
ErrorReply(kind, code) == Response(kind, code, NoCommand, 0, NoArtifact, <<>>)

Init ==
    /\ doc = [head |-> 0, latest |-> 0, draft |-> 0, published |-> 0]
    /\ deltas = <<>>
    /\ audits = {}
    /\ receipts = [k \in Keys |-> 0]
    /\ jobs = [r \in Revisions |-> Job("Absent", 0)] /\ cleanup = {}
    /\ indexed = NoArtifact
    /\ gate = [phase |-> "Open", epoch |-> 0, canRead |-> TRUE,
                canWrite |-> TRUE, canPublish |-> TRUE]
    /\ pending = NoRead
    /\ reply = NoReply

PublishAuthorized == gate.phase = "Open" /\ gate.canPublish
QueueFull == \E r \in Revisions : jobs[r].phase = "Queued"
Target(kind) == IF kind = "Publish" THEN doc.draft ELSE doc.published

PutDraft ==
    /\ gate.phase = "Open" /\ gate.canWrite
    /\ doc.latest < MaxRevisions
    /\ doc' = [doc EXCEPT !.head = @ + 1, !.latest = @ + 1, !.draft = doc.latest + 1]
    /\ reply' = NoReply
    /\ UNCHANGED <<deltas, audits, receipts, jobs, cleanup, indexed, gate, pending>>

\* Keys are implicitly scoped to one trusted publisher, also namespaced by method.
CanCommit(c) ==
    /\ PublishAuthorized /\ receipts[Key(c)] = 0
    /\ c.expected = doc.head \/ Fault = "stale-cas"
    /\ c.revision # 0 /\ c.revision = Target(c.kind)
    /\ (c.kind = "Publish" \/ Fault = "block-withdraw") =>
           (~QueueFull \/ Fault = "publish-overflow")

Commit(c, sendReply) ==
    /\ CanCommit(c)
    /\ LET n == Len(deltas) + 1 IN
       /\ doc' = IF c.kind = "Publish"
                 THEN [doc EXCEPT !.head = @ + 1, !.draft = 0, !.published = c.revision]
                 ELSE [doc EXCEPT !.head = @ + 1, !.published = 0]
       /\ deltas' = Append(deltas, c)
       /\ audits' = audits \cup {n}
       /\ receipts' = IF Fault = "omit-receipt" THEN receipts ELSE [receipts EXCEPT ![Key(c)] = n]
       /\ jobs' = IF c.kind = "Publish" THEN [jobs EXCEPT ![c.revision] = Job("Queued", 0)] ELSE jobs
       \* Withdrawal reserves a safety cleanup intent, not a build queue slot.
       /\ cleanup' = IF c.kind = "Withdraw" /\ Fault # "omit-cleanup" THEN cleanup \cup {n} ELSE cleanup
       /\ reply' = IF sendReply THEN WriteReply(c, "Committed", n) ELSE NoReply
    /\ UNCHANGED <<indexed, gate, pending>>

\* A failed transaction leaves the draft/published heads and the whole write bundle unchanged.
AbortWrite(c) ==
    /\ CanCommit(c)
    /\ reply' = ErrorReply(c.kind, "Aborted")
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate, pending>>

ClassifyRetry(c) ==
    /\ PublishAuthorized
    /\ LET n == receipts[Key(c)] IN
       /\ n # 0
       /\ reply' = IF c = deltas[n] \/ Fault = "reuse-key"
                   THEN WriteReply(c, "Replay", n)
                   ELSE ErrorReply(c.kind, "RequestIdReused")
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate, pending>>

\* Fresh ids are interchangeable within a method; canonicalize their allocation.
FreshMutation ==
    \E kind \in Mutations :
        LET ids == {i \in RequestIds : receipts[<<kind, i>>] = 0}
            r == Target(kind)
        IN /\ ids # {} /\ r # 0
           /\ LET id == CHOOSE i \in ids : \A j \in ids : i <= j IN
              \E expected \in {doc.head, doc.head - 1} :
                  LET c == Command(kind, id, expected, r)
                  IN \/ Commit(c, TRUE) \/ Commit(c, FALSE) \/ AbortWrite(c)

RetryMutation ==
    \E k \in Keys :
        LET n == receipts[k] IN
        /\ n # 0
        /\ LET original == deltas[n]
               changedHead == [original EXCEPT !.expected = doc.head]
               changedRevision == [original EXCEPT !.revision = (IF @ = 1 THEN 2 ELSE 1)]
           IN \/ ClassifyRetry(original)
              \/ ClassifyRetry(changedHead)
              \/ /\ MaxRevisions >= 2
                 /\ ClassifyRetry(changedRevision)

\* The durable row keeps its fence across expiration; an older result may still arrive.
Claim(r) ==
    /\ r = doc.published /\ jobs[r].phase \in {"Queued", "Expired"}
    /\ jobs[r].fence < MaxFence
    /\ jobs' = [jobs EXCEPT ![r] = Job("Running", jobs[r].fence + 1)]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, cleanup, indexed, gate, pending>>

Expire(r) ==
    /\ jobs[r].phase = "Running"
    /\ jobs' = [jobs EXCEPT ![r].phase = "Expired"]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, cleanup, indexed, gate, pending>>

Activate(r, f) ==
    /\ PublishAuthorized /\ doc.published = r
    /\ jobs[r].phase = "Running"
    /\ jobs[r].fence = f \/ Fault = "stale-fence"
    /\ indexed' = Artifact(r, f)
    /\ jobs' = [jobs EXCEPT ![r].phase = "Done"]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, cleanup, gate, pending>>

Retire(r) ==
    /\ r # doc.published
    /\ jobs[r].phase \in {"Queued", "Running", "Expired"}
    /\ jobs' = [jobs EXCEPT ![r].phase = "Retired"]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, cleanup, indexed, gate, pending>>

BuildStep == \E r \in Revisions :
    \/ Claim(r) \/ Expire(r) \/ Retire(r)
    \/ \E f \in 1..jobs[r].fence : Activate(r, f)

\* Closing the scope is durable before writing permissions, reopening after confirmation.
CloseGate ==
    /\ gate.phase = "Open" /\ gate.epoch < MaxEpoch
    /\ gate' = [gate EXCEPT !.phase = "Closed", !.epoch = @ + 1]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, pending>>

ApplyPolicy(permission) ==
    /\ gate.phase = "Closed"
    /\ gate' = [gate EXCEPT ![permission] = ~@, !.phase = "Applied"]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, pending>>

OpenGate ==
    /\ gate.phase = "Applied"
    /\ gate' = [gate EXCEPT !.phase = "Open"]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, pending>>

StartRead(kind, r, f, span) ==
    /\ gate.phase = "Open" /\ pending = NoRead /\ r \in Revisions
    /\ pending' = Snapshot(kind, r, f, span, doc.published, gate.epoch)
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate>>

StartReadStep ==
    \/ StartRead("GetDocument", doc.published, 0, <<>>)
    \/ StartRead("Search", indexed.revision, indexed.fence, ChunkSpan)
    \/ \E r \in 1..doc.latest, span \in EvidenceSpans : StartRead("GetEvidence", r, 0, span)

CheckPermission ==
    /\ pending.kind \in Reads /\ pending.proof = "Pending"
    /\ \E p \in {IF gate.canRead THEN "Allow" ELSE "Deny", "Unknown"} :
           pending' = [pending EXCEPT !.proof = p]
    /\ reply' = NoReply
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate>>

CurrentArtifact(p) == p.kind # "Search" \/ Artifact(p.revision, p.fence) = indexed
ValidSpan(p) == IF p.kind = "GetDocument" THEN p.span = <<>> ELSE ValidRange(p.span)

MayRelease ==
    /\ pending.proof = "Allow" \/ (Fault = "unknown-auth" /\ pending.proof = "Unknown")
    /\ gate.phase = "Open"
    /\ (Fault = "stale-auth" \/ (gate.canRead /\ pending.epoch = gate.epoch))
    /\ (pending.publishedAtStart = doc.published \/ Fault \in {"stale-source", "stale-publication-proof"})
    /\ pending.revision = (IF Fault = "stale-source" THEN pending.publishedAtStart ELSE doc.published)
    /\ CurrentArtifact(pending)
    /\ ValidSpan(pending) \/ Fault = "invalid-span"

\* The action is the release transaction, not the network send or receipt of bytes.
FinishRead ==
    /\ pending.kind \in Reads /\ pending.proof # "Pending"
    /\ reply' = IF MayRelease
                THEN Response(pending.kind, "Released", NoCommand, 0,
                              Artifact(pending.revision, pending.fence), pending.span)
                ELSE ErrorReply(pending.kind, "Denied")
    /\ pending' = NoRead
    /\ UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed, gate>>

Next ==
    \/ PutDraft \/ FreshMutation \/ RetryMutation \/ BuildStep
    \/ CloseGate \/ OpenGate \/ \E p \in {"canRead", "canWrite", "canPublish"} : ApplyPolicy(p)
    \/ StartReadStep \/ CheckPermission \/ FinishRead

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ doc \in [head : Versions, latest : RevisionOrNone, draft : RevisionOrNone,
                published : RevisionOrNone]
    /\ Len(deltas) \in SequenceOrNone /\ deltas \in Seq(CommandType)
    /\ audits \subseteq SequenceOrNone \ {0}
    /\ receipts \in [Keys -> SequenceOrNone]
    /\ jobs \in [Revisions -> [phase : JobPhases, fence : Fences]]
    /\ cleanup \subseteq SequenceOrNone \ {0}
    /\ indexed \in [revision : RevisionOrNone, fence : Fences]
    /\ gate \in [phase : {"Open", "Closed", "Applied"}, epoch : 0..MaxEpoch,
                 canRead : BOOLEAN, canWrite : BOOLEAN, canPublish : BOOLEAN]
    /\ pending \in [kind : Reads \cup {"None"}, revision : RevisionOrNone,
                    fence : Fences, span : Spans, publishedAtStart : RevisionOrNone,
                    epoch : 0..MaxEpoch, proof : Proofs]

\* Check outputs on transitions, including those whose ProtocolState was already seen.
TypedReplies ==
    [][reply' \in [kind : Mutations \cup Reads \cup {"None"},
                   code : {"None", "Committed", "Aborted", "Replay", "RequestIdReused", "Released", "Denied"},
                   request : CommandType \cup {NoCommand}, seq : SequenceOrNone, cleanupJob : SequenceOrNone,
                   artifact : [revision : RevisionOrNone, fence : Fences], span : Spans]]_vars

HeadsTrackHistory ==
    /\ doc.head = doc.latest + Len(deltas)
    /\ doc.draft \in {0, doc.latest}
    /\ doc.published = IF Len(deltas) = 0 THEN 0
                       ELSE IF deltas[Len(deltas)].kind = "Publish"
                            THEN deltas[Len(deltas)].revision ELSE 0
    /\ \A c \in {deltas[i] : i \in DOMAIN deltas} : c.revision <= doc.latest

DurableMutationBundle ==
    /\ audits = DOMAIN deltas
    /\ cleanup = {i \in DOMAIN deltas : deltas[i].kind = "Withdraw"}
    /\ \A i \in DOMAIN deltas : receipts[Key(deltas[i])] = i
    /\ \A k \in Keys : receipts[k] = 0 \/
           (receipts[k] \in DOMAIN deltas /\ Key(deltas[receipts[k]]) = k)
    /\ \A r \in Revisions : (jobs[r].phase # "Absent") <=>
           (\E i \in DOMAIN deltas : deltas[i].kind = "Publish" /\ deltas[i].revision = r)

ReviewedVersion ==
    [][IF Len(deltas') > Len(deltas)
       THEN LET c == deltas'[Len(deltas')] IN
            /\ c.expected = doc.head
            /\ IF c.kind = "Publish" THEN c.revision = doc.draft ELSE c.revision = doc.published
       ELSE TRUE]_vars

WriteWithoutCommitIsInert ==
    [][reply'.code \in {"Replay", "Aborted", "RequestIdReused"} =>
       UNCHANGED <<doc, deltas, audits, receipts, jobs, cleanup, indexed>>]_vars

ReplayMatchesOriginal ==
    [][reply'.code = "Replay" =>
       /\ PublishAuthorized
       /\ reply'.seq \in DOMAIN deltas
       /\ reply'.request = deltas[reply'.seq]
       /\ receipts[Key(reply'.request)] = reply'.seq
       /\ IF reply'.kind = "Withdraw" THEN reply'.cleanupJob = reply'.seq /\ reply'.cleanupJob \in cleanup
          ELSE reply'.cleanupJob = 0]_vars

WithdrawIndependentOfQueue ==
    (PublishAuthorized /\ QueueFull /\ doc.published # 0) =>
        \A id \in RequestIds : receipts[<<"Withdraw", id>>] = 0 =>
            ENABLED Commit(Command("Withdraw", id, doc.head, doc.published), TRUE)

PublishBackpressure == QueueFull =>
    \A id \in RequestIds : ~ENABLED Commit(Command("Publish", id, doc.head, doc.draft), TRUE)

CurrentLeaseActivation ==
    [][indexed' # indexed =>
       LET r == indexed'.revision IN
       /\ r = doc.published /\ r \in Revisions
       /\ jobs[r].phase = "Running" /\ indexed'.fence = jobs[r].fence
       /\ jobs'[r].phase = "Done"
       /\ PublishAuthorized]_vars

PublishedArtifactOnly ==
    [][reply'.code = "Released" =>
       /\ reply'.artifact.revision = doc.published /\ doc.published # 0
       /\ reply'.kind = pending.kind
       /\ reply'.kind = "Search" => reply'.artifact = indexed]_vars

AuthorizedAtRelease ==
    [][reply'.code = "Released" =>
       /\ gate.phase = "Open" /\ gate.canRead
       /\ pending.proof = "Allow" /\ pending.epoch = gate.epoch]_vars

PinnedPublicationAtRelease ==
    [][reply'.code = "Released" /\ reply'.artifact.revision = doc.published =>
        pending.publishedAtStart = doc.published]_vars

EvidenceCoordinates ==
    [][reply'.code = "Released" /\ reply'.kind \in {"Search", "GetEvidence"} =>
       /\ ValidRange(reply'.span)
       /\ reply'.kind = "Search" => reply'.span = ChunkSpan
       /\ reply'.span = pending.span /\ reply'.artifact.revision = pending.revision]_vars

\* Negated reachability witnesses; only enabled individually by the test runner.
NoRawReadBeforeIndex ==
    [][~(reply'.kind = "GetDocument" /\ reply'.code = "Released"
         /\ doc.draft # 0 /\ indexed.revision # doc.published)]_vars
NoSearchHit == [][~(reply'.kind = "Search" /\ reply'.code = "Released")]_vars
NoEvidenceRead ==
    [][~(reply'.kind = "GetEvidence" /\ reply'.code = "Released" /\ reply'.span = <<3, 9>>)]_vars
NoReplayAfterWithdraw ==
    [][~(reply'.kind = "Publish" /\ reply'.code = "Replay" /\ doc.published = 0)]_vars
NoWithdrawCleanupReplay ==
    [][~(reply'.kind = "Withdraw" /\ reply'.code = "Replay" /\ doc.published = 0 /\
        indexed.revision = reply'.request.revision /\ cleanup = {reply'.cleanupJob})]_vars
NoOldEvidenceDeniedAfterWithdraw ==
    [][~(reply'.kind = "GetEvidence" /\ reply'.code = "Denied" /\ doc.published = 0 /\
        pending.proof = "Allow" /\ pending.publishedAtStart = indexed.revision /\ indexed.revision # 0)]_vars
NoEvidenceCrossesPublish ==
    [][~(reply'.kind = "GetEvidence" /\ reply'.code = "Denied" /\ pending.proof = "Allow" /\
        pending.publishedAtStart = 0 /\ pending.revision = doc.published /\ doc.published # 0 /\
        pending.epoch = gate.epoch /\ gate.phase = "Open" /\ gate.canRead /\ ValidSpan(pending))]_vars
=============================================================================
