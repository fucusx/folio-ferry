------------------------------ MODULE Upload ------------------------------
EXTENDS Naturals, Sequences

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"new", "edit", "validation"}

(* One host-allocated upload/object slot, two representative chunks, one clock
   boundary and one import task. The edit case has an existing publication and
   permits one competing PutDraft; the new case starts with an unallocated head.
   Gateway syntax and host authentication are assumed. Lib/actor/delegation in
   Ctx are authenticated inputs, not assertions in the wire body. The alternate
   contexts represent each distinct binding mismatch. Digests, MIME observations
   and parsing are symbolic results of trusted adapters, not implementations.
   Retention here means this job's explicit pin. Clock, parsing, completion,
   abort/expiry cleanup and attachment cleanup have no fairness guarantee. *)
VARIABLES session, parts, stored, object, expired, enabled, targetState, job, doc, manual
vars == <<session, parts, stored, object, expired, enabled, targetState, job, doc, manual>>

Ctx(a, d, k) == [actor |-> a, delegation |-> d, kb |-> k]
Owner == Ctx("owner", "d1", "kb1")
Contexts == {Owner, Ctx("other", "d1", "kb1"), Ctx("owner", "d2", "kb1"), Ctx("owner", "d1", "kb2")}
UploadId == "upload1"
BlobId == "allocated-blob1"
DocId == "doc1"
Parent == "collection1"
WrongParent == "collection2"
Limits == [part |-> 2, total |-> 3]
AllowedTypes == {"text/plain", "text/markdown"}

Size(p) == CASE p = "A" -> 1 [] p = "B" -> 2 [] p = "empty" -> 0 [] OTHER -> 3
PartDigest(p) == CASE p = "A" -> "ha" [] p = "B" -> "hb" [] OTHER -> "other-part"
LengthOf(s) == CASE Len(s) = 0 -> 0 [] Len(s) = 1 -> Size(s[1]) [] OTHER -> Size(s[1]) + Size(s[2])
DigestOf(s) == IF s = <<"A", "B">> THEN "hab" ELSE "other-content"
ObservedType(s) == IF s = <<"A", "B">> THEN "text/plain" ELSE "unsupported"
ValidDeclaration == [length |-> 3, digest |-> "hab", mime |-> "text/plain"]
Declarations == IF Scenario # "validation" THEN {ValidDeclaration} ELSE
    {ValidDeclaration, [ValidDeclaration EXCEPT !.length = 2],
     [ValidDeclaration EXCEPT !.digest = "wrong"],
     [ValidDeclaration EXCEPT !.mime = "text/markdown"],
     [ValidDeclaration EXCEPT !.mime = "unsupported"],
     [ValidDeclaration EXCEPT !.length = 4]}

\* Synthetic server clock: this fixture crosses one fixed session deadline.
SessionDeadline == 3
Header(s, v, n, b) == [state |-> s, version |-> v, nextPart |-> n, received |-> b,
                       expiresAt |-> IF s = "unused" THEN 0 ELSE SessionDeadline]
Unused == [head |-> Header("unused", 0, 1, 0), binding |-> Owner,
           declaration |-> ValidDeclaration, finish |-> "none"]
NoBlob == [id |-> "none", length |-> 0, digest |-> "none", mime |-> "none"]
EmptyStorage == [present |-> FALSE, bytes |-> <<>>]
NoObject == [ref |-> NoBlob, present |-> FALSE, bytes |-> <<>>]
NoJob == [state |-> "none", ref |-> NoBlob, target |-> "none", parent |-> "none", expected |-> 0,
          binding |-> Owner, config |-> 0]
NoDoc == [version |-> 0, draft |-> 0, published |-> 0, revisions |-> <<>>]

Init ==
    /\ session = Unused /\ parts = <<>> /\ stored = EmptyStorage /\ object = NoObject
    /\ expired = FALSE /\ enabled = TRUE /\ targetState = "ready" /\ job = NoJob /\ manual = FALSE
    /\ doc = IF Scenario = "edit" THEN [NoDoc EXCEPT !.version = 2, !.published = 1, !.revisions = <<"prior">>]
             ELSE NoDoc

TargetConfig == IF targetState = "reconfigured" THEN 2 ELSE 1
TargetWritable == targetState \notin {"removed", "revoked"}
State == session.head.state
BindingMatches(ctx, u) == ctx = session.binding /\ u = UploadId
AtSession(ctx, u) == State # "unused" /\ BindingMatches(ctx, u)
OpenAt(ctx, u, e) == AtSession(ctx, u) /\ State = "open" /\ ~expired /\ session.head.version = e
GetUpload(ctx, u) ==
    IF State # "unused" /\ (BindingMatches(ctx, u) \/ (Fault = "wrong-binding" /\ u = UploadId))
    THEN LET header == session.head IN
         <<CASE Fault = "stale-reconnect" /\ State = "open" -> [header EXCEPT !.version = 1, !.nextPart = 1]
              [] Fault = "missing-upload-expiry" -> [header EXCEPT !.expiresAt = 0]
              [] OTHER -> header>>
    ELSE <<>>

BeginUpload(ctx, e, declaration) ==
    /\ State = "unused" /\ ~expired /\ enabled /\ ctx = Owner /\ e = 0
    /\ declaration.length \in 1..Limits.total /\ declaration.mime \in AllowedTypes
    /\ session' = [head |-> Header("open", 1, 1, 0), binding |-> ctx,
                   declaration |-> declaration, finish |-> "none"]
    /\ UNCHANGED <<parts, stored, object, expired, enabled, targetState, job, doc, manual>>

ReplayBegin(ctx, e, declaration) ==
    IF ~AtSession(ctx, UploadId) THEN <<"hidden">>
    ELSE IF e = 0 /\ declaration = session.declaration THEN <<"replay", Header("open", 1, 1, 0)>>
    ELSE <<"request-id-reused">>

PartRequest(n, body, digest, e) == [part |-> n, bytes |-> body, digest |-> digest, expected |-> e]
GoodPart(n) == IF n = 1 THEN "A" ELSE "B"
ExpectedAppend(n) == PartRequest(n, GoodPart(n), PartDigest(GoodPart(n)), n)
AppendRequests ==
    LET n == session.head.nextPart
        good == ExpectedAppend(n)
    IN IF Scenario # "validation" THEN {good} ELSE
        {good, [good EXCEPT !.part = IF n = 1 THEN 2 ELSE 1],
         [good EXCEPT !.expected = IF n = 1 THEN 0 ELSE 1],
         [good EXCEPT !.digest = "wrong-part"],
         [good EXCEPT !.bytes = "empty", !.digest = PartDigest("empty")],
         [good EXCEPT !.bytes = "oversized", !.digest = PartDigest("oversized")]}

(* A committed chunk stores request and original acknowledgement; its immutable
   staging key is represented by the receipt's position in the parts sequence. *)
AppendUpload(ctx, u, key, req) ==
    /\ enabled \/ Fault = "append-disabled"
    /\ OpenAt(ctx, u, req.expected) /\ key = Len(parts) + 1 /\ key <= 2
    /\ (req.part = session.head.nextPart \/ Fault = "skip-part")
    /\ req.digest = PartDigest(req.bytes) /\ Size(req.bytes) \in 1..Limits.part
    /\ session.head.received + Size(req.bytes) <= session.declaration.length
    /\ LET head == Header("open", session.head.version + 1, session.head.nextPart + 1,
                          session.head.received + Size(req.bytes))
       IN /\ session' = [session EXCEPT !.head = head]
          /\ parts' = Append(parts, [request |-> req, response |-> head])
    /\ stored' = [present |-> TRUE, bytes |-> Append(stored.bytes, req.bytes)]
    /\ UNCHANGED <<object, expired, enabled, targetState, job, doc, manual>>

ReplayAppend(ctx, u, key, req) ==
    IF ~AtSession(ctx, u) \/ key \notin 1..Len(parts) THEN <<"hidden">>
    ELSE IF req = parts[key].request \/ Fault = "accept-changed" THEN <<"replay", parts[key].response>>
    ELSE <<"request-id-reused">>

AcceptedBytes == [i \in 1..Len(parts) |-> parts[i].request.bytes]
AsBlob(s) == [id |-> BlobId, length |-> LengthOf(s), digest |-> DigestOf(s), mime |-> ObservedType(s)]
MatchesDeclaration(ref) ==
    ref.length = session.declaration.length /\ ref.digest = session.declaration.digest
    /\ ref.mime = session.declaration.mime /\ ref.mime \in AllowedTypes
PersistedValid ==
    /\ stored.present /\ stored.bytes = AcceptedBytes
    /\ MatchesDeclaration(AsBlob(stored.bytes))

CompleteUpload(ctx, u, e) ==
    /\ OpenAt(ctx, u, e) /\ enabled
    /\ session.head.received = session.declaration.length
    /\ (PersistedValid \/ Fault = "skip-persisted-check")
    /\ session' = [session EXCEPT !.head.state = "complete", !.head.version = @ + 1,
                                 !.finish = "complete"]
    /\ object' = [present |-> TRUE, ref |-> AsBlob(stored.bytes), bytes |-> stored.bytes]
    /\ stored' = EmptyStorage
    /\ UNCHANGED <<parts, expired, enabled, targetState, job, doc, manual>>

AbortUpload(ctx, u, e) ==
    /\ OpenAt(ctx, u, e)
    /\ session' = [session EXCEPT !.head.state = "aborted", !.head.version = @ + 1,
                                 !.finish = "abort"]
    /\ UNCHANGED <<parts, stored, object, expired, enabled, targetState, job, doc, manual>>

(* The finish method is part of the idempotency key. Terminal session headers
   never change after a committed finish, so they are the original receipt. *)
ReplayFinish(ctx, u, method, expected) ==
    IF ~AtSession(ctx, u) \/ session.finish # method THEN <<"hidden">>
    ELSE IF expected # session.head.version - 1 THEN <<"request-id-reused">>
    ELSE IF method = "complete" THEN <<"replay", [session |-> session.head, blob |-> object.ref]>>
    ELSE <<"replay", session.head>>

Expire ==
    /\ State # "unused" /\ ~expired /\ expired' = TRUE
    /\ session' = IF State = "open" THEN [session EXCEPT !.head.state = "expired", !.head.version = @ + 1]
                  ELSE session
    /\ UNCHANGED <<parts, stored, object, enabled, targetState, job, doc, manual>>
CollectStaging ==
    /\ State \in {"aborted", "expired"} /\ stored.present /\ stored' = EmptyStorage
    /\ UNCHANGED <<session, parts, object, expired, enabled, targetState, job, doc, manual>>

(* Representative failed/mismatched storage observation and runtime changes.
   No overwrite of a committed object; a corrupt/missing stage is never frozen. *)
LoseStagedBytes ==
    /\ Scenario = "validation" /\ State = "open" /\ stored.present
    /\ session.head.received = session.declaration.length
    /\ stored' = EmptyStorage
    /\ UNCHANGED <<session, parts, object, expired, enabled, targetState, job, doc, manual>>
DisableUploads ==
    /\ enabled /\ ~expired
    /\ IF Scenario = "validation" THEN State = "open"
       ELSE Scenario = "new" /\ State = "complete" /\ job.state \in {"none", "pending"}
    /\ enabled' = FALSE
    /\ UNCHANGED <<session, parts, stored, object, expired, targetState, job, doc, manual>>

ExactObject(ref) == object.present /\ ref = object.ref /\ ref = AsBlob(object.bytes)
TargetMatches(k, p, target, e) ==
    /\ k = Owner.kb /\ p = Parent /\ e = doc.version
    /\ IF target = "new" THEN doc.version = 0 ELSE target = DocId /\ doc.version > 0
ImportDocument(ctx, p, target, e, ref) ==
    /\ enabled \/ Fault = "import-disabled"
    /\ AtSession(ctx, UploadId) /\ State = "complete" /\ ~expired
    /\ job = NoJob /\ ExactObject(ref) /\ TargetWritable /\ TargetMatches(ctx.kb, p, target, e)
    /\ job' = [state |-> "pending", ref |-> ref, target |-> target, parent |-> p, expected |-> e,
               binding |-> ctx, config |-> TargetConfig]
    /\ UNCHANGED <<session, parts, stored, object, expired, enabled, targetState, doc, manual>>

CollectObject ==
    /\ expired /\ object.present /\ (job.state # "pending" \/ Fault = "collect-pinned")
    /\ object' = [object EXCEPT !.present = FALSE, !.bytes = <<>>]
    /\ UNCHANGED <<session, parts, stored, expired, enabled, targetState, job, doc, manual>>

ChangeTarget(state) ==
    /\ job.state = "pending" /\ targetState = "ready"
    /\ (state = "removed" => Scenario = "new")  \* only the empty parent can be deleted
    /\ targetState' = state
    /\ UNCHANGED <<session, parts, stored, object, expired, enabled, job, doc, manual>>

AddDraft(body) == [doc EXCEPT !.version = @ + 1, !.draft = Len(doc.revisions) + 1,
                              !.revisions = Append(@, body)]
PutDraft ==
    /\ Scenario = "edit" /\ job.state = "pending" /\ ~manual /\ TargetWritable
    /\ manual' = TRUE /\ doc' = AddDraft("manual")
    /\ UNCHANGED <<session, parts, stored, object, expired, enabled, targetState, job>>

ImportMaySave ==
    /\ enabled \/ Fault = "late-disabled-import"
    /\ ExactObject(job.ref) /\ job.binding = session.binding /\ job.config = TargetConfig
    /\ (TargetWritable \/ (Fault = "skip-parent-recheck" /\ targetState = "removed"))
    /\ LET expected == IF Fault = "ignore-import-version" THEN doc.version ELSE job.expected
       IN TargetMatches(job.binding.kb, job.parent, job.target, expected)

(* Parsed normalized body is a trusted adapter value; failed parsing abstracts
   bad UTF-8 or excessive normalized size. No I/O or link retrieval is modeled. *)
FinishImport(parseOK) ==
    /\ job.state = "pending"
    /\ IF ImportMaySave /\ parseOK
       THEN /\ job' = [job EXCEPT !.state = "succeeded"] /\ doc' = AddDraft("parsed")
       ELSE /\ job' = [job EXCEPT !.state = IF ~ImportMaySave THEN "stale" ELSE "parse-failed"]
            /\ UNCHANGED doc
    /\ UNCHANGED <<session, parts, stored, object, expired, enabled, targetState, manual>>

Versions == {session.head.version, IF session.head.version = 0 THEN 1 ELSE session.head.version - 1}
SourceRequests == {object.ref, [object.ref EXCEPT !.digest = "replacement"],
                   [object.ref EXCEPT !.mime = "text/markdown"],
                   [object.ref EXCEPT !.length = 0], [object.ref EXCEPT !.id = "arbitrary"]}
Next ==
    \/ \E ctx \in Contexts, e \in {0, 1}, decl \in Declarations: BeginUpload(ctx, e, decl)
    \/ \E ctx \in Contexts, u \in {UploadId, "unknown"}, key \in 1..2, req \in AppendRequests:
           AppendUpload(ctx, u, key, req)
    \/ \E ctx \in Contexts, u \in {UploadId, "unknown"}, e \in Versions:
           CompleteUpload(ctx, u, e) \/ AbortUpload(ctx, u, e)
    \/ Expire \/ CollectStaging \/ LoseStagedBytes \/ DisableUploads
    \/ Scenario # "validation" /\ (\E ctx \in Contexts, p \in {Parent, WrongParent},
          target \in {DocId, "new"}, e \in {0, doc.version}, ref \in SourceRequests:
              ImportDocument(ctx, p, target, e, ref))
    \/ CollectObject \/ PutDraft
    \/ \E state \in {"removed", "revoked", "reconfigured"}: ChangeTarget(state)
    \/ \E parseOK \in BOOLEAN: FinishImport(parseOK)
Spec == Init /\ [][Next]_vars

SessionIsolation ==
    /\ \A ctx \in Contexts \ {Owner}: GetUpload(ctx, UploadId) = <<>>
    /\ GetUpload(Owner, "unknown") = <<>>
    /\ State # "unused" => session.binding = Owner
ReconnectReadsCommittedParts ==
    LET view == GetUpload(Owner, UploadId) IN
    IF State = "unused" THEN view = <<>>
    ELSE /\ Len(view) = 1
         /\ view[1].state = State /\ view[1].expiresAt = SessionDeadline
         /\ view[1].received = LengthOf(AcceptedBytes) /\ view[1].nextPart = Len(parts) + 1
         /\ view[1].version = 1 + Len(parts) + (IF State = "open" THEN 0 ELSE 1)
ConfirmedParts ==
    /\ session.head.nextPart = Len(parts) + 1 /\ session.head.received = LengthOf(AcceptedBytes)
    /\ \A i \in 1..Len(parts):
          /\ parts[i].request.part = i /\ parts[i].request.expected = i
          /\ parts[i].request.digest = PartDigest(parts[i].request.bytes)
          /\ Size(parts[i].request.bytes) \in 1..Limits.part
          /\ parts[i].response.version = i + 1 /\ parts[i].response.nextPart = i + 1
          /\ parts[i].response.received = LengthOf(SubSeq(AcceptedBytes, 1, i))
    /\ session.head.received <= session.declaration.length
ReceiptsDoNotAcceptChanges ==
    /\ State # "unused" =>
          /\ ReplayBegin(Owner, 0, session.declaration) = <<"replay", Header("open", 1, 1, 0)>>
          /\ ReplayBegin(Owner, 0, [session.declaration EXCEPT !.digest = "replacement"]) = <<"request-id-reused">>
    /\ \A i \in 1..Len(parts):
       /\ ReplayAppend(Owner, UploadId, i, parts[i].request) = <<"replay", parts[i].response>>
       /\ ReplayAppend(Owner, UploadId, i, [parts[i].request EXCEPT !.digest = "changed"]) = <<"request-id-reused">>
       /\ \A ctx \in Contexts \ {Owner}: ReplayAppend(ctx, UploadId, i, parts[i].request) = <<"hidden">>
CompletionAuthenticatesStorage == [][State # "complete" /\ session'.head.state = "complete" =>
    /\ State = "open" /\ ~expired /\ enabled
    /\ stored.present /\ stored.bytes = AcceptedBytes
    /\ object'.bytes = stored.bytes /\ object'.ref = AsBlob(stored.bytes)
    /\ object'.ref.length = session.declaration.length /\ object'.ref.digest = session.declaration.digest
    /\ object'.ref.mime = session.declaration.mime /\ object'.ref.mime \in AllowedTypes]_vars
FinishedObjectImmutable == [][State = "complete" =>
    /\ session' = session /\ object'.ref = object.ref /\ parts' = parts
    /\ IF object'.present THEN object.present /\ object'.bytes = object.bytes
       ELSE ~object.present \/ (expired /\ job.state # "pending")]_vars
ClosedUploadStep == State \in {"aborted", "expired"} => UNCHANGED <<session, parts, object>>
TerminalUploadIsClosed == [][ClosedUploadStep]_vars
UploadAppendEnabled == [][Len(parts') > Len(parts) => enabled]_vars
PinProtectsObject == job.state = "pending" => ExactObject(job.ref)
ImportAdmission == [][job = NoJob /\ job' # NoJob =>
    /\ enabled /\ State = "complete" /\ ~expired /\ object.present /\ job'.ref = object.ref
    /\ job'.binding = Owner /\ targetState \notin {"removed", "revoked"}
    /\ job'.parent = Parent /\ job'.expected = doc.version /\ job'.config = TargetConfig
    /\ IF doc.version = 0 THEN job'.target = "new" ELSE job'.target = DocId]_vars
ImportCommitStep == job.state = "pending" /\ job'.state # "pending" =>
    IF job'.state = "succeeded" THEN
       /\ enabled /\ job.expected = doc.version /\ targetState \notin {"removed", "revoked"}
       /\ job.config = TargetConfig /\ object.present /\ object.ref = job.ref
       /\ doc'.version = doc.version + 1 /\ doc'.draft = Len(doc.revisions) + 1
       /\ doc'.revisions = Append(doc.revisions, "parsed") /\ doc'.published = doc.published
    ELSE doc' = doc
ImportCommitContract == [][ImportCommitStep]_vars

NoImportAfterExpiryWithPin == [][~(job.state = "pending" /\ job'.state = "succeeded" /\ expired
    /\ object.present /\ doc.version = 0 /\ doc'.draft = 1 /\ doc'.published = 0)]_vars
NoImportCollectionAfterSuccess == [](~(job.state = "succeeded" /\ expired /\ ~object.present
    /\ doc.draft = 1 /\ doc.revisions[1] = "parsed"))
NoImportVersionConflict == [](~(job.state = "stale" /\ targetState = "ready" /\ manual /\ job.expected + 1 = doc.version
    /\ doc.revisions[doc.draft] = "manual" /\ doc.published = 1))
NoImportMissingParent == [](~(job.state = "stale" /\ targetState = "removed" /\ doc = NoDoc))
NoImportOutdatedConfig == [](~(job.state = "stale" /\ targetState = "reconfigured" /\ doc = NoDoc))
NoReconnectAfterUploadsDisabled == [](~(State = "open" /\ ~enabled /\ Len(parts) = 1 /\
    GetUpload(Owner, UploadId) = <<Header("open", 2, 2, 1)>> /\
    GetUpload(Ctx("owner", "d2", "kb1"), UploadId) = <<>>))
NoDisabledAbortWithoutAppend == [][~(State = "open" /\ session'.head.state = "aborted" /\ ~enabled /\
    Len(parts) = 1 /\ session.declaration = ValidDeclaration /\ ~expired /\
    ~ENABLED AppendUpload(Owner, UploadId, 2, ExpectedAppend(2)))]_vars
NoDisabledImportAdmission == [](~(State = "complete" /\ ~enabled /\ ~expired /\ job = NoJob /\
    ExactObject(object.ref) /\ TargetWritable /\ doc = NoDoc /\
    ~ENABLED ImportDocument(Owner, Parent, "new", 0, object.ref)))
NoDisabledPendingImportRejected == [][~(job.state = "pending" /\ job'.state = "stale" /\ ~enabled /\
    targetState = "ready" /\ ExactObject(job.ref) /\ job.expected = doc.version /\ doc' = doc)]_vars
NoExpiredUploadRead == [](~(State = "expired" /\ Len(parts) = 1 /\
    GetUpload(Owner, UploadId) = <<Header("expired", 3, 2, 1)>>))
NoAbortCleanup == [](~(State = "aborted" /\ Len(parts) > 0 /\ ~stored.present))
NoExpiryCleanup == [](~(State = "expired" /\ Len(parts) > 0 /\ ~stored.present))
NoCompletedReplay == [](~(State = "complete" /\ Len(parts) = 2
    /\ ReplayAppend(Owner, UploadId, 1, ExpectedAppend(1)) = <<"replay", Header("open", 2, 2, 1)>>
    /\ ReplayAppend(Owner, UploadId, 1, [ExpectedAppend(1) EXCEPT !.part = 2]) = <<"request-id-reused">>
    /\ ReplayFinish(Owner, UploadId, "complete", 3) = <<"replay", [session |-> Header("complete", 4, 3, 3), blob |-> object.ref]>>
    /\ ReplayFinish(Owner, UploadId, "complete", 2) = <<"request-id-reused">>))
=============================================================================
