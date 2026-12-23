----------------------------- MODULE Catalog -----------------------------
EXTENDS Naturals, Sequences
P == INSTANCE ReadPaging

CONSTANTS Scenario, Fault
ASSUME Scenario \in {"objects", "library", "archive", "queries"}

(* Bounded workloads: one mutable server-allocated slot of each kind, a second
   populated library/collection for trusted-parent comparisons, and two immutable
   document revisions. B stays unchanged. The separate queries workload adds
   immutable catalog rows and a one-source evidence dependency, two page calls,
   and one interference (or an archive/revalidate/restore cycle).
   ACL install is independent of SQL activation:
   even after the relation exists, delayed/lost confirmation may leave it pending.
   Operations below abstract catalog lock/CAS transactions; no fairness or promise
   of ACL confirmation, restore, handle completion, or physical cleanup. *)
VARIABLES kb, collections, doc, blockers, recovery, readHandle, workHandle, mutation,
          queryState, attempt, step
catalog == <<kb, collections, doc, blockers, recovery, readHandle, workHandle, mutation>>
vars == <<catalog, queryState, attempt, step>>

A == "a"
B == "b"
C == "c"
Other == "other"
HiddenCol == "hidden"
SecondCol == "more"
TailCol == "tail"
CollectionIds == <<C, HiddenCol, SecondCol, Other, TailCol>>
D == "d"
HiddenDoc == "h"
OtherCollectionDoc == "s"
OtherTagDoc == "t"
TailDoc == "u"
Source == "source"
Root == "root"
Admin == "admin"
Direct == "direct"
Reader == "reader"
Editor == "editor"
Publisher == "publisher"
Actors == {Admin, Direct, Reader, Editor, Publisher}
Libraries == {A, B}
CollectionSet == {C, HiddenCol, SecondCol, Other, TailCol}
Scopes == {Root} \cup CollectionSet

Library(s, v, ready) ==
    [state |-> s, version |-> v, installed |-> ready, epoch |-> 0,
     metadata |-> "original", config |-> IF v = 0 THEN 0 ELSE 1, baseline |-> 0]
Collection(k, s, v, ready) ==
    [parent |-> k, state |-> s, version |-> v, installed |-> ready, metadata |-> "original"]
Document(s, p, v, ready, revisions, draft, published) ==
    [state |-> s, kb |-> A, parent |-> p, version |-> v, installed |-> ready,
     revisions |-> revisions, draft |-> draft, published |-> published]
NoHandle == [epoch |-> 0, revision |-> 0, result |-> "none"]
NoCursor == <<>>

Init ==
    /\ kb = [k \in Libraries |->
                 IF k = A /\ Scenario = "library" THEN Library("unused", 0, FALSE)
                 ELSE Library("active", 1, TRUE)]
    /\ collections = [c \in Scopes \ {Root} |->
          IF c = Other THEN Collection(B, "active", 1, TRUE)
          ELSE IF Scenario = "queries" \/ (Scenario = "archive" /\ c = C)
               THEN Collection(A, "active", 1, TRUE)
          ELSE Collection(A, "unused", 0, FALSE)]
    /\ CASE Scenario = "archive" -> doc = Document("active", C, 2, TRUE, <<"first">>, 0, 1)
         [] Scenario = "queries" -> doc \in {
                Document("active", C, 3, TRUE, <<"first", "replacement">>, 2, 1),
                Document("active", C, 4, TRUE, <<"first", "replacement">>, 0, 2)}
         [] OTHER -> doc = Document("unused", Root, 0, FALSE, <<>>, 0, 0)
    /\ blockers = {}
    /\ recovery = [config |-> <<>>, sources |-> <<>>]
    /\ readHandle = NoHandle /\ workHandle = NoHandle
    /\ mutation = [op |-> "none", kb |-> A, parent |-> Root, expected |-> 0]
    /\ queryState = [event |-> "none", now |-> 0, policy |-> 0, source |-> "current"]
    /\ attempt = "none" /\ step = 0

Active(k) == kb[k].state = "active"
KbManage(a, k) == a = Admin /\ k \in Libraries
KbRead(a, k) == KbManage(a, k) \/ (a = Reader /\ k = A)
CollectionManage(a, c) == KbManage(a, collections[c].parent)
(* authz/schema.zed: a child block overrides parent read, and a direct child
   grant does not imply permission to enumerate its parent. *)
CollectionRead(a, c) ==
    (KbRead(a, collections[c].parent) \/ (a = Editor /\ c = SecondCol))
    /\ ((Fault = "parent-only" /\ queryState.policy = 1) \/ ~(a = Reader /\ c \in {HiddenCol, TailCol}))
DocWrite(a) == a \in {Admin, Editor}
DocPublish(a) == a \in {Admin, Publisher}
DocManage(a) == a = Admin
DocRead(a, d) ==
    IF d = D THEN a \in Actors
    ELSE IF d \in {HiddenDoc, TailDoc} THEN a = Admin
         ELSE a \in {Admin, Editor, Publisher, Reader}
ParentWrite(a, k, p) == IF p = Root THEN KbManage(a, k) ELSE CollectionManage(a, p)
ParentOpen(k, p) ==
    IF p = Root THEN Active(k)
    ELSE /\ Active(k) /\ collections[p].state = "active"
         /\ collections[p].parent = k
DocOpen(k, d) == k = doc.kb /\ d = D /\ Active(k) /\ doc.state = "active"
Present(s) == s \in {"pending", "active"}

(* api/content.proto, docs/业务契约.md §§1–2 and authz/权限协议.md:
   zero or one result for Get; ordered authorized summaries feed List pages.
   Missing/denied details collapse to no projection. IDs are storage-resolved. *)
GetKnowledgeBase(a, k) ==
    IF (Active(k) /\ KbRead(a, k)) \/ (kb[k].state = "archived" /\ KbManage(a, k))
    THEN <<[id |-> k, state |-> kb[k].state, version |-> kb[k].version,
            config |-> kb[k].config, metadata |-> kb[k].metadata]>> ELSE <<>>
ListKnowledgeBases(a, includeArchived) ==
    SelectSeq(<<A, B>>, LAMBDA k: GetKnowledgeBase(a, k) # <<>>
                                  /\ (includeArchived \/ Active(k)))
GetCollection(a, k, c) ==
    IF ParentOpen(k, c) /\ CollectionRead(a, c)
    THEN <<[id |-> c, kb |-> collections[c].parent, version |-> collections[c].version,
            metadata |-> collections[c].metadata]>> ELSE <<>>
ListCollections(a, k) ==
    IF Active(k) /\ KbRead(a, k)
    THEN SelectSeq(CollectionIds, LAMBDA c: GetCollection(a, k, c) # <<>>) ELSE <<>>

CanSeeHead(a) == DocWrite(a) \/ DocPublish(a) \/ DocManage(a)
GetDocumentHead(a, k, d) ==
    IF DocOpen(k, d) /\ CanSeeHead(a)
       /\ ~(Fault = "closed-empty-head" /\ doc.draft = 0 /\ doc.published = 0)
    THEN <<[version |-> doc.version, draft |-> doc.draft, published |-> doc.published]>>
    ELSE <<>>

(* One frozen evidence coordinate; "unproven" includes a known revocation or
   an unavailable source grant. Adapter proves the full source closure under the
   current trusted context and supplies a final coherent authorization snapshot.
   This bound is one edge, not graph traversal or UTF-8 range/size validation. *)
SourceCurrent(a) == a \in Actors /\ Active(A) /\ queryState.source = "current"
HasDependency(d, r) == Scenario = "queries" /\ d = D /\ r = 2
RevisionUsable(a, d, r) ==
    ~HasDependency(d, r) \/ SourceCurrent(a) \/ Fault = "unchecked-source"
GetEvidence(a, k, d, r) ==
    IF k = A /\ IF d = Source THEN Scenario = "queries" /\ r = 1 /\ SourceCurrent(a)
               ELSE DocOpen(k, d) /\ DocRead(a, d) /\ r # 0 /\ r = doc.published
                    /\ RevisionUsable(a, d, r)
    THEN <<[document |-> d, revision |-> r]>> ELSE <<>>

DocIds == IF Scenario = "queries" THEN <<D, HiddenDoc, OtherCollectionDoc, OtherTagDoc, TailDoc>> ELSE <<D>>
DocParent(d) == IF d = D THEN doc.parent ELSE IF d = OtherCollectionDoc THEN SecondCol ELSE C
DocTags(d, r) == CASE d = OtherTagDoc -> {"guide", "Local"}
                   [] d = D /\ Scenario = "queries" /\ r = 2 -> {"Guide", "Local", "RevisionTwo"}
                   [] d = D -> {"Guide", "Local"} [] OTHER -> {"Guide"}
ReadDocOpen(k, d) ==
    IF d = D THEN DocOpen(k, d) ELSE Scenario = "queries" /\ k = A /\ Active(k) /\ d \in {HiddenDoc, OtherCollectionDoc, OtherTagDoc, TailDoc}
PublishedView(view) == IF view = "default" THEN "published" ELSE view
ViewRevision(a, d, view, r) ==
    CASE view = "published" /\ r = 0 /\ DocRead(a, d) -> IF d = D THEN doc.published ELSE 1
      [] view = "draft" /\ r = 0 /\ (DocWrite(a) \/ DocPublish(a) \/ Fault = "public-draft") ->
              IF d = D THEN doc.draft ELSE 0
      [] view = "history" /\ d = D /\ (DocWrite(a) \/ Fault = "public-history") -> r
      [] OTHER -> 0
GetDocument(a, k, d, view, r) ==
    LET v == PublishedView(view)
        n == ViewRevision(a, d, v, r) IN
    IF ReadDocOpen(k, d) /\ n \in 1..(IF d = D THEN Len(doc.revisions) ELSE 1)
       /\ RevisionUsable(a, d, n)
    THEN <<[revision |-> n, body |-> IF d = D THEN doc.revisions[n] ELSE d,
            collection |-> DocParent(d), tags |-> DocTags(d, n), view |-> v,
            version |-> IF CanSeeHead(a) \/ Fault = "reader-head-version"
                        THEN (IF d = D THEN doc.version ELSE 2) ELSE 0]>>
    ELSE <<>>
CollectionMatches(d, p) == p = "all" \/ DocParent(d) = p \/ Fault = "ignore-collection-filter"
TagMatches(tag, tags) == tag = "" \/ tag \in tags \/ Fault = "ignore-tag-filter"
ListDocuments(a, k, p, view, tag) ==
    LET v == PublishedView(view) IN
    IF v \in {"published", "draft"}
    THEN SelectSeq(DocIds, LAMBDA d: LET found == GetDocument(a, k, d, v, 0) IN
              IF found = <<>> THEN FALSE ELSE CollectionMatches(d, p) /\ TagMatches(tag, found[1].tags))
    ELSE <<>>
ListRevisions(a, k, d) ==
    IF DocOpen(k, d) /\ (DocWrite(a) \/ (Fault = "publisher-history-list" /\ DocPublish(a)))
    THEN SelectSeq(<<2, 1>>, LAMBDA r: r <= Len(doc.revisions) /\ RevisionUsable(a, d, r)) ELSE <<>>

Mark(op, k, p, e) == mutation' = [op |-> op, kb |-> k, parent |-> p, expected |-> e]
CAS(e, v) == e = v \/ (Fault = "stale-version" /\ e > 0)
Versions(v) == IF v = 0 THEN {0, 1} ELSE {v, v - 1}

PutKnowledgeBase(a, create, e) ==
    /\ Scenario = "library"
    /\ IF create
       THEN /\ a = Admin                    \* host can-create capability
            /\ kb[A].state = "unused" /\ e = 0
            /\ kb' = [kb EXCEPT ![A] = Library("pending", 1, FALSE)]
       ELSE /\ Active(A) /\ KbManage(a, A) /\ CAS(e, kb[A].version)
            /\ kb[A].metadata = "original"
            /\ kb' = [kb EXCEPT ![A].metadata = "replaced", ![A].version = @ + 1]
    /\ Mark("putKb", A, Root, e)
    /\ UNCHANGED <<collections, doc, blockers, recovery, readHandle, workHandle>>

PutCollection(a, k, create, e) ==
    /\ Scenario \in {"objects", "queries"} /\ Active(k)
    /\ IF create
       THEN /\ KbManage(a, k) /\ k = A      \* allocate the slot in the tested library
            /\ collections[C].state = "unused" /\ e = 0
            /\ collections' = [collections EXCEPT ![C] = Collection(k, "pending", 1, FALSE)]
       ELSE /\ collections[C].state = "active" /\ CollectionManage(a, C)
            /\ (k = collections[C].parent \/ Fault = "wrong-parent")
            /\ CAS(e, collections[C].version) /\ collections[C].metadata = "original"
            /\ collections' = [collections EXCEPT ![C].metadata = "replaced", ![C].version = @ + 1]
    /\ Mark("putCol", k, C, e)
    /\ UNCHANGED <<kb, doc, blockers, recovery, readHandle, workHandle>>

PutDraft(a, k, p, create, e) ==
    /\ Scenario \in {"objects", "archive"}
    /\ (ParentOpen(k, p) \/ (Fault = "edit-archived" /\ kb[k].state = "archived"
                           /\ k = doc.kb /\ p = doc.parent))
    /\ IF create
       THEN /\ Scenario = "objects"
            /\ k = A /\ doc.state = "unused" /\ e = 0 /\ ParentWrite(a, k, p)
            /\ doc' = Document("pending", p, 1, FALSE, <<"first">>, 1, 0)
       ELSE /\ k = doc.kb /\ doc.state = "active" /\ DocWrite(a) /\ p = doc.parent /\ CAS(e, doc.version)
            /\ Len(doc.revisions) = 1
            /\ doc' = [doc EXCEPT !.version = @ + 1, !.draft = 2,
                                  !.revisions = Append(@, "replacement")]
    /\ Mark("putDraft", k, p, e)
    /\ UNCHANGED <<kb, collections, blockers, recovery, readHandle, workHandle>>

InstallACL(target) ==
    /\ CASE target = A -> /\ kb[A].state = "pending" /\ ~kb[A].installed
                           /\ kb' = [kb EXCEPT ![A].installed = TRUE]
                           /\ UNCHANGED <<collections, doc>>
         [] target = C -> /\ collections[C].state = "pending" /\ ~collections[C].installed
                           /\ Active(collections[C].parent)
                           /\ collections' = [collections EXCEPT ![C].installed = TRUE]
                           /\ UNCHANGED <<kb, doc>>
         [] target = D -> /\ doc.state = "pending" /\ ~doc.installed
                           /\ ParentOpen(doc.kb, doc.parent)
                           /\ doc' = [doc EXCEPT !.installed = TRUE]
                           /\ UNCHANGED <<kb, collections>>
    /\ UNCHANGED <<blockers, recovery, readHandle, workHandle, mutation>>

ActivateACL(target) ==
    /\ CASE target = A -> /\ kb[A].state = "pending" /\ (kb[A].installed \/ Fault = "acl-open")
                           /\ kb' = [kb EXCEPT ![A].state = "active"]
                           /\ UNCHANGED <<collections, doc>>
         [] target = C -> /\ collections[C].state = "pending"
                           /\ (collections[C].installed \/ Fault = "acl-open")
                           /\ Active(collections[C].parent)
                           /\ collections' = [collections EXCEPT ![C].state = "active"]
                           /\ UNCHANGED <<kb, doc>>
         [] target = D -> /\ doc.state = "pending" /\ (doc.installed \/ Fault = "acl-open")
                           /\ ParentOpen(doc.kb, doc.parent)
                           /\ doc' = [doc EXCEPT !.state = "active"]
                           /\ UNCHANGED <<kb, collections>>
    /\ UNCHANGED <<blockers, recovery, readHandle, workHandle, mutation>>

RestoreInputsMatch == recovery.config = <<kb[A].config>> /\ recovery.sources = <<doc.published>>
ArchiveKnowledgeBase(a, e, target) ==
    /\ Scenario \in {"library", "archive", "queries"}
    /\ KbManage(a, A) /\ CAS(e, kb[A].version)
    /\ IF target = "archived"
       THEN Active(A) /\ kb[A].epoch = 0      \* one archive/restore cycle
       ELSE /\ kb[A].state = "archived"
            /\ (RestoreInputsMatch \/ Fault = "restore-unchecked")
    /\ kb' = [kb EXCEPT ![A].state = target, ![A].version = @ + 1, ![A].epoch = @ + 1]
    /\ Mark("archive", A, Root, e)
    /\ UNCHANGED <<collections, doc, blockers, recovery, readHandle, workHandle>>

(* Host observations can disagree and be retried. Sources are single-document
   publication coordinates, or 0 when no source is published. *)
Revalidate(kind, good) ==
    LET target == IF kind = "config" THEN kb[A].config ELSE doc.published
        observed == IF good THEN target ELSE target + 1
    IN /\ kb[A].state = "archived" /\ recovery[kind] # <<observed>>
       /\ recovery' = [recovery EXCEPT ![kind] = <<observed>>]
    /\ UNCHANGED <<kb, collections, doc, blockers, readHandle, workHandle, mutation>>

RegisterBlocker(kind) ==
    /\ Scenario = "library" /\ Active(A) /\ kb[A].epoch = 0 /\ blockers = {}
    /\ blockers' = {kind}
    /\ UNCHANGED <<kb, collections, doc, recovery, readHandle, workHandle, mutation>>

DrainBlocker(kind) ==
    /\ kb[A].state = "archived" /\ kind \in blockers
    /\ blockers' = blockers \ {kind}
    /\ UNCHANGED <<kb, collections, doc, recovery, readHandle, workHandle, mutation>>

LiveCollections(k) == {c \in Scopes \ {Root}: collections[c].parent = k /\ Present(collections[c].state)}
LiveDocument(k) == doc.kb = k /\ Present(doc.state)
DeleteKnowledgeBase(a, e, confirm) ==
    /\ KbManage(a, A) /\ CAS(e, kb[A].version) /\ confirm = A
    /\ (kb[A].state = "archived" \/ (Fault = "delete-active-library" /\ Active(A)))
    /\ ((LiveCollections(A) = {} /\ ~LiveDocument(A)) \/ Fault = "delete-nonempty-library")
    /\ (blockers = {} \/ Fault = "delete-busy")
    /\ kb' = [kb EXCEPT ![A].state = "deleted", ![A].version = @ + 1]
    /\ Mark("deleteKb", A, Root, e)
    /\ UNCHANGED <<collections, doc, blockers, recovery, readHandle, workHandle>>

DeleteCollection(a, k, e) ==
    /\ Scenario = "objects" /\ ParentOpen(k, C) /\ CollectionManage(a, C)
    /\ CAS(e, collections[C].version)
    /\ (~(LiveDocument(k) /\ doc.parent = C) \/ Fault = "delete-nonempty")
    /\ collections' = [collections EXCEPT ![C].state = "deleted", ![C].version = @ + 1]
    /\ Mark("deleteCol", k, C, e)
    /\ UNCHANGED <<kb, doc, blockers, recovery, readHandle, workHandle>>

(* Local Publish/Withdraw only represent the pointer transitions needed by this
   model; Publication owns the real release transaction, audit, jobs and evidence. *)
DraftCommand(a, k, e, r, op) ==
    /\ Scenario \in {"objects", "queries"} /\ DocOpen(k, D) /\ CAS(e, doc.version)
    /\ CASE op = "discard" -> /\ DocWrite(a) /\ r = doc.draft /\ r # 0
                               /\ doc' = [doc EXCEPT !.draft = 0, !.version = @ + 1]
         [] op = "publish" -> /\ DocPublish(a) /\ r = doc.draft /\ r # 0
                               /\ doc' = [doc EXCEPT !.draft = 0, !.published = r, !.version = @ + 1]
         [] op = "withdraw" -> /\ DocPublish(a) /\ r = doc.published /\ r # 0
                                /\ doc' = [doc EXCEPT !.published = 0, !.version = @ + 1]
    /\ Mark(op, k, doc.parent, e)
    /\ UNCHANGED <<kb, collections, blockers, recovery, readHandle, workHandle>>
DiscardDraft(a, k, e, r) == DraftCommand(a, k, e, r, "discard")
Publish(a, k, e, r) == DraftCommand(a, k, e, r, "publish")
Withdraw(a, k, e, r) == DraftCommand(a, k, e, r, "withdraw")

DeleteDocument(a, k, e) ==
    /\ Scenario = "objects" /\ DocOpen(k, D) /\ DocManage(a) /\ CAS(e, doc.version)
    /\ (doc.published = 0 \/ Fault = "delete-published")
    /\ doc' = [doc EXCEPT !.state = "deleted", !.draft = 0, !.published = 0, !.version = @ + 1]
    /\ Mark("deleteDoc", k, doc.parent, e)
    /\ UNCHANGED <<kb, collections, blockers, recovery, readHandle, workHandle>>

Capture(h) ==
    /\ Scenario = "archive" /\ h = NoHandle
    /\ DocOpen(A, D) /\ doc.published # 0
    /\ h' = [epoch |-> kb[A].epoch, revision |-> doc.published, result |-> "pending"]
CurrentHandle(h) == DocOpen(A, D) /\ h.revision = doc.published /\ h.epoch = kb[A].epoch
Finalize(h, fault) ==
    /\ h.result = "pending"
    /\ h' = [h EXCEPT !.result =
                  IF CurrentHandle(h) \/ (Fault = fault /\ DocOpen(A, D) /\ h.revision = doc.published)
                  THEN "accepted" ELSE "stale"]
ReadHandleStep ==
    /\ (Capture(readHandle) \/ Finalize(readHandle, "stale-read"))
    /\ UNCHANGED <<kb, collections, doc, blockers, recovery, workHandle, mutation>>
WorkerHandleStep ==
    /\ (Capture(workHandle) \/ Finalize(workHandle, "stale-worker"))
    /\ UNCHANGED <<kb, collections, doc, blockers, recovery, readHandle, mutation>>

Lifecycle ==
    \/ \E a \in Actors, create \in BOOLEAN, e \in Versions(kb[A].version): PutKnowledgeBase(a, create, e)
    \/ \E a \in Actors, k \in Libraries, create \in BOOLEAN, e \in Versions(collections[C].version):
           PutCollection(a, k, create, e)
    \/ \E a \in Actors, k \in Libraries, p \in Scopes, create \in BOOLEAN, e \in Versions(doc.version):
           PutDraft(a, k, p, create, e)
    \/ \E target \in {A, C, D}: InstallACL(target) \/ ActivateACL(target)
    \/ \E a \in Actors, e \in Versions(kb[A].version), target \in {"archived", "active"}:
           ArchiveKnowledgeBase(a, e, target)
    \/ \E kind \in {"config", "sources"}, good \in BOOLEAN: Revalidate(kind, good)
    \/ \E kind \in {"upload", "job", "retention"}: RegisterBlocker(kind) \/ DrainBlocker(kind)
    \/ \E a \in Actors, e \in Versions(kb[A].version), confirm \in Libraries: DeleteKnowledgeBase(a, e, confirm)
    \/ \E a \in Actors, k \in Libraries, e \in Versions(collections[C].version): DeleteCollection(a, k, e)
    \/ \E a \in Actors, k \in Libraries, e \in Versions(doc.version), r \in 0..2:
           DiscardDraft(a, k, e, r) \/ Publish(a, k, e, r) \/ Withdraw(a, k, e, r)
    \/ \E a \in Actors, k \in Libraries, e \in Versions(doc.version): DeleteDocument(a, k, e)
    \/ ReadHandleStep \/ WorkerHandleStep

(* Page/PageInfo (common.proto), content.proto's three directory/content lists,
   and 架构与运行规约 §02. The host supplies verified real actor, effective
   subject, delegation, and auth policy generation; none come from list filters.
   Normalized request includes method, target, filters, limit and byte budget.
   Adapter supplies deterministic ID order (revision DESC for history), vetted
   row summaries, and encoded incremental costs after reserving the envelope
   and opaque cursor. ListKnowledgeBases reuses the same pipeline on its
   independently tested includeArchived projection (no page actions for that
   RPC in this bound); archive admin metadata is not a grant on child rows.
   Get operations are not paginated. The two-tick lifetime and small byte/row
   limits only exercise boundaries, not the adapter's default wire limits. *)
Context(actor, subject, delegation) == [actor |-> actor, subject |-> subject, delegation |-> delegation]
Request(op, k, target, view, tag, limit, budget, who) ==
    [op |-> op, kb |-> k, target |-> target, view |-> PublishedView(view), tag |-> tag,
     limit |-> limit, budget |-> budget, who |-> who]
ReaderCtx == Context(Reader, Reader, "delegation-0")
EditorCtx == Context(Editor, Editor, "none")
PublisherCtx == Context(Publisher, Publisher, "none")
CollectionRequest(n, b) == Request("collections", A, "none", "none", "", n, b, ReaderCtx)
DocumentRequest(p, v, t, n, b, who) == Request("documents", A, p, v, t, n, b, who)
RevisionRequest(who) == Request("revisions", A, D, "none", "", 1, 4, who)
FirstRequests == {
    CollectionRequest(1, 4), CollectionRequest(2, 4), CollectionRequest(2, 2),
    CollectionRequest(2, 1), CollectionRequest(3, 4),
    DocumentRequest("all", "default", "", 2, 4, ReaderCtx),
    DocumentRequest("all", "published", "", 3, 6, ReaderCtx),
    DocumentRequest(C, "published", "", 1, 4, ReaderCtx),
    DocumentRequest(C, "published", "", 2, 4, ReaderCtx),
    DocumentRequest("all", "published", "Guide", 2, 4, ReaderCtx),
    DocumentRequest(C, "published", "Guide", 1, 4, ReaderCtx),
    DocumentRequest("all", "published", "Local", 1, 4, ReaderCtx),
    DocumentRequest("all", "published", "RevisionTwo", 1, 4, ReaderCtx),
    DocumentRequest("all", "draft", "RevisionTwo", 1, 4, PublisherCtx),
    DocumentRequest("all", "draft", "Guide", 1, 4, ReaderCtx),
    DocumentRequest("all", "history", "Guide", 1, 4, EditorCtx),
    RevisionRequest(EditorCtx), RevisionRequest(PublisherCtx)}

VisibleKeys(q) ==
    LET a == q.who.subject IN
    CASE q.op = "collections" -> ListCollections(a, q.kb)
      [] q.op = "documents" -> ListDocuments(a, q.kb, q.target, q.view, q.tag)
      [] q.op = "revisions" -> ListRevisions(a, q.kb, q.target)

DocumentSummary(item) == [revision |-> item.revision, title |-> item.body,
    collection |-> item.collection, tags |-> item.tags, view |-> item.view, version |-> item.version]
RevisionSummary(r) == [revision |-> r, title |-> doc.revisions[r],
    view |-> CASE r = doc.published -> "published" [] r = doc.draft -> "draft" [] OTHER -> "history"]
Summary(q, key) ==
    CASE q.op = "collections" -> GetCollection(q.who.subject, q.kb, key)[1]
      [] q.op = "documents" -> DocumentSummary(GetDocument(q.who.subject, q.kb, key, q.view, 0)[1])
      [] q.op = "revisions" -> RevisionSummary(key)
Rows(q, keys) == [i \in 1..Len(keys) |-> [key |-> keys[i], item |-> Summary(q, keys[i])]]
Cost(key) == IF key \in {HiddenCol, TailCol, HiddenDoc, TailDoc} THEN 5 ELSE 2
Costs(q, keys) == [i \in 1..Len(keys) |-> IF q.op = "revisions" THEN 2 ELSE Cost(keys[i])]
(* For this finite model the selected visible keys plus their resource versions
   identify the ordered snapshot. Ordinary readers bind published revision
   numbers, not invisible draft-only head changes. Source observations have
   no effect on independent rows; invalid dependent rows leave the snapshot. *)
PageVersions(q, keys) ==
    LET a == q.who.subject IN
    [i \in 1..Len(keys) |->
        LET key == keys[i] IN
        <<key, CASE q.op = "collections" -> collections[key].version
                 [] q.op = "revisions" -> doc.version
                 [] OTHER -> <<ViewRevision(a, key, q.view, 0),
                                IF CanSeeHead(a) \/ Fault = "bind-hidden-head"
                                THEN (IF key = D THEN doc.version ELSE 2) ELSE 0>>>>]
PageBinding(q, keys) == [query |-> IF Fault = "unbound-query" THEN "ignored" ELSE <<q.op, q.view, q.tag, q.limit, q.budget>>,
    resource |-> IF Fault = "unbound-target" THEN "ignored" ELSE <<q.kb, q.target>>,
    actor |-> IF Fault = "unbound-actor" THEN "ignored" ELSE q.who.actor,
    subject |-> IF Fault = "unbound-subject" THEN "ignored" ELSE q.who.subject,
    delegation |-> IF Fault = "unbound-delegation" THEN "ignored" ELSE q.who.delegation,
    versions |-> IF Fault = "unbound-version" THEN "ignored" ELSE PageVersions(q, keys),
    epoch |-> IF Fault = "unbound-epoch" THEN 0 ELSE kb[q.kb].epoch,
    policy |-> IF Fault = "unbound-policy" THEN 0 ELSE queryState.policy]
PageResult(status, rows, cursor) == [status |-> status, items |-> rows, cursor |-> cursor]
RawKeys(q) ==
    CASE q.op = "collections" -> SelectSeq(CollectionIds, LAMBDA c: ParentOpen(q.kb, c))
      [] q.op = "documents" -> SelectSeq(DocIds, LAMBDA d:
            LET r == ViewRevision(Admin, d, q.view, 0) IN
            ReadDocOpen(q.kb, d) /\ r # 0 /\ CollectionMatches(d, q.target) /\ TagMatches(q.tag, DocTags(d, r)))
      [] q.op = "revisions" -> IF DocOpen(q.kb, q.target) THEN <<2, 1>> ELSE <<>>
PageRead(q, cursor) ==
    LET visible == VisibleKeys(q)
        binding == PageBinding(q, visible)
        stale == IF cursor = NoCursor THEN FALSE
                 ELSE ~P!PageCursorValid(cursor[1], binding, IF Fault = "unbound-expiry" THEN 0 ELSE queryState.now)
        after == IF cursor = NoCursor \/ stale THEN 0 ELSE cursor[1].after
        keys == IF Fault = "preauth-page" THEN RawKeys(q) ELSE visible
        \* Isolate slot consumption from byte consumption in the controls.
        sizes == IF Fault = "preauth-page" THEN [i \in 1..Len(keys) |-> 2] ELSE Costs(q, keys)
        budget == IF Fault = "preauth-bytes" /\ q.op # "revisions" /\ Len(RawKeys(q)) > Len(visible) /\ Len(visible) > 0
                  THEN 0 ELSE q.budget
    IN IF stale /\ Fault # "restart-stale" THEN PageResult("ABORTED", <<>>, NoCursor)
       ELSE IF q.op = "documents" /\ q.view = "history" THEN PageResult("INVALID_ARGUMENT", <<>>, NoCursor)
       ELSE IF after > Len(keys) THEN PageResult("ABORTED", <<>>, NoCursor)
       ELSE LET page == P!PageSlice(keys, sizes, after, q.limit, budget)
                more == page.more \/ (Fault = "hidden-next" /\ Len(visible) > 0 /\ page.nextAfter < Len(RawKeys(q)))
                allowed == IF Fault = "preauth-page"
                           THEN SelectSeq(page.items, LAMBDA key: key \in {visible[i]: i \in 1..Len(visible)})
                           ELSE page.items
            IN IF page.oversized THEN PageResult("RESOURCE_EXHAUSTED", <<>>, NoCursor)
               ELSE PageResult("OK", Rows(q, allowed),
                               IF more THEN <<P!PageCursor(binding, page.nextAfter, queryState.now + 2)>> ELSE NoCursor)

ChangeRequest(q, event) ==
    CASE event = "actor" -> [q EXCEPT !.who.actor = IF @ = Reader THEN Editor ELSE Reader]
      [] event = "subject" -> [q EXCEPT !.who.subject = IF @ = Reader THEN Editor ELSE Admin]
      [] event = "delegation" -> [q EXCEPT !.who.delegation = "delegation-1"]
      [] event = "target" -> [q EXCEPT !.target = IF @ = "all" THEN C ELSE "all"]
      [] event = "library" -> [q EXCEPT !.kb = B]
      [] event = "filter" -> [q EXCEPT !.tag = IF @ = "" THEN "Local" ELSE "Guide"]
      [] event = "view" -> [q EXCEPT !.view = "draft"]
      [] event = "query" -> [q EXCEPT !.op = "documents", !.target = "all", !.view = "published"]
      [] OTHER -> q

RequestEvents == {"actor", "subject", "delegation", "target", "library", "filter", "view", "query"}
Interference == {"expiry", "policy", "withdrawn", "unproven", "version", "archive", "discard"}
FirstPage(q) ==
    /\ step = 0 /\ step' = 1
    /\ attempt' = [q |-> q, first |-> PageRead(q, NoCursor), resume |-> q,
                   second |-> PageResult("none", <<>>, NoCursor)]
    /\ UNCHANGED <<catalog, queryState>>
ContinuePage(event) ==
    /\ step = 1 /\ step' = 2 /\ attempt.first.cursor # NoCursor
    /\ LET q == ChangeRequest(attempt.q, event) IN
         attempt' = [attempt EXCEPT !.resume = q, !.second = PageRead(q, attempt.first.cursor)]
    /\ queryState' = [queryState EXCEPT !.event = IF event = "same" THEN @ ELSE event]
    /\ UNCHANGED catalog
AlterQuerySnapshot(event) ==
    /\ step = 1 /\ queryState.event = "none"
    /\ CASE event = "version" -> PutCollection(Admin, A, FALSE, collections[C].version)
         [] event = "discard" -> attempt.q.op = "documents"
               /\ attempt.q.view = "published" /\ DiscardDraft(Editor, A, doc.version, doc.draft)
         [] event = "archive" -> ArchiveKnowledgeBase(Admin, kb[A].version, "archived")
         [] OTHER -> UNCHANGED catalog
    /\ queryState' = [queryState EXCEPT !.event = event,
          !.now = IF event = "expiry" THEN 2 ELSE @,
          !.policy = IF event = "policy" THEN 1 ELSE @,
          !.source = IF event \in {"withdrawn", "unproven"} THEN event ELSE @]
    /\ UNCHANGED <<step, attempt>>
QueryStep ==
    \/ \E q \in FirstRequests: FirstPage(q)
    \/ IF step # 1 THEN FALSE ELSE
       IF queryState.event = "none"
       THEN \E e \in RequestEvents \cup {"same"}:
            /\ CASE e \in {"target", "filter", "view"} -> attempt.q.op = "documents"
                 [] e = "query" -> attempt.q.op = "collections"
                 [] OTHER -> TRUE
            /\ ContinuePage(e)
       ELSE ContinuePage("same")
    \/ \E event \in Interference: AlterQuerySnapshot(event)
    \/ /\ step = 1 /\ queryState.event = "archive"
       /\ (\E kind \in {"config", "sources"}: Revalidate(kind, TRUE))
          \/ ArchiveKnowledgeBase(Admin, kb[A].version, "active")
       /\ UNCHANGED <<queryState, step, attempt>>
Next == IF Scenario = "queries" THEN QueryStep ELSE Lifecycle /\ UNCHANGED <<queryState, attempt, step>>
Spec == Init /\ [][Next]_vars

ReadyRequiresProof ==
    /\ \A k \in Libraries: kb[k].state \in {"active", "archived", "deleted"} => kb[k].installed
    /\ \A c \in CollectionSet: collections[c].state \in {"active", "deleted"} => collections[c].installed
    /\ doc.state \in {"active", "deleted"} => doc.installed
ParentConsistency ==
    /\ collections[Other].parent = B /\ doc.kb = A
    /\ \A c \in CollectionSet \ {Other}: collections[c].parent = A
    /\ \A k \in Libraries: LiveCollections(k) # {} \/ LiveDocument(k) => kb[k].state \in {"active", "archived"}
    /\ Present(doc.state) /\ doc.parent # Root =>
          /\ Present(collections[doc.parent].state) /\ collections[doc.parent].parent = doc.kb

CatalogCASAndOwnership == [][
    /\ (kb[A].version' # kb[A].version => mutation'.expected = kb[A].version /\ mutation'.kb = A)
    /\ (collections[C].version' # collections[C].version =>
            mutation'.expected = collections[C].version /\ mutation'.kb = collections[C].parent)
    /\ (doc.version' # doc.version => mutation'.expected = doc.version /\ mutation'.kb = doc.kb
            /\ mutation'.parent = IF doc.state = "unused" THEN doc'.parent ELSE doc.parent)]_vars

DeletionGuards == [][
    /\ (kb[A].state # "deleted" /\ kb[A].state' = "deleted" =>
            kb[A].state = "archived" /\ LiveCollections(A) = {} /\ ~LiveDocument(A) /\ blockers = {})
    /\ (doc.state # "deleted" /\ doc.state' = "deleted" => doc.published = 0)]_vars
NoIdReuse == [][
    /\ (kb[A].state = "deleted" => kb[A]' = kb[A])
    /\ (collections[C].state = "deleted" => collections[C]' = collections[C])
    /\ (doc.state = "deleted" => doc' = doc)]_vars
ImmutableRevisions == [][
    /\ \A r \in 1..Len(doc.revisions): doc'.revisions[r] = doc.revisions[r]
    /\ doc.state # "unused" => doc'.parent = doc.parent]_vars
EditingPreservesPublication == [][
    doc.version' # doc.version /\ mutation'.op \in {"putDraft", "discard"} =>
       doc'.published = doc.published /\ (mutation'.op = "discard" => doc'.draft = 0)]_vars
RestoreRequiresRevalidation == [][
    kb[A].state = "archived" /\ kb[A].state' = "active" =>
        recovery.config = <<kb[A].config>> /\ recovery.sources = <<doc.published>>]_vars
ArchivedCatalogFrozen == [][kb[A].state = "archived" => UNCHANGED <<doc, collections>>]_vars
CurrentReadHandle == [][readHandle.result = "pending" /\ readHandle'.result = "accepted" =>
    kb[A].state = "active" /\ readHandle.epoch = kb[A].epoch /\ readHandle.revision = doc.published]_vars
CurrentWorkerHandle == [][workHandle.result = "pending" /\ workHandle'.result = "accepted" =>
    kb[A].state = "active" /\ workHandle.epoch = kb[A].epoch /\ workHandle.revision = doc.published]_vars

Visibility ==
    /\ \A k \in Libraries:
          /\ GetKnowledgeBase(Direct, k) = <<>> /\ ListCollections(Direct, k) = <<>>
          /\ kb[k].state # "active" =>
               /\ GetKnowledgeBase(Reader, k) = <<>>
               /\ \A a \in Actors, c \in CollectionSet: GetCollection(a, k, c) = <<>>
    /\ GetCollection(Admin, B, C) = <<>> /\ GetDocument(Admin, B, D, "published", 0) = <<>>
    /\ \A a \in {Direct, Reader}:
          /\ GetDocumentHead(a, A, D) = <<>> /\ ListRevisions(a, A, D) = <<>>
          /\ ListDocuments(a, A, "all", "draft", "") = <<>> /\ ListDocuments(a, A, "all", "history", "") = <<>>
          /\ \A r \in 1..Len(doc.revisions): GetDocument(a, A, D, "history", r) = <<>>
          /\ LET seen == GetDocument(a, A, D, "published", 0) IN
               IF doc.state = "active" /\ Active(A) /\ doc.published # 0
                  /\ (Scenario # "queries" \/ doc.published = 1 \/ queryState.source = "current")
               THEN seen = <<[revision |-> doc.published, body |-> doc.revisions[doc.published],
                              collection |-> doc.parent, tags |-> IF Scenario = "queries" /\ doc.published = 2
                                  THEN {"Guide", "Local", "RevisionTwo"} ELSE {"Guide", "Local"},
                              view |-> "published", version |-> 0]>>
               ELSE seen = <<>>
    /\ (doc.state # "active" \/ ~Active(A)) =>
          /\ \A a \in Actors, view \in {"published", "draft", "history"}, r \in 0..2:
                 GetDocument(a, A, D, view, r) = <<>>

DocumentRoles ==
    LET opened == doc.state = "active" /\ Active(A)
        head == IF opened THEN <<[version |-> doc.version, draft |-> doc.draft, published |-> doc.published]>> ELSE <<>>
    IN /\ \A a \in {Editor, Publisher}: GetDocumentHead(a, A, D) = head
       /\ \A a \in {Editor, Publisher}:
            IF opened /\ doc.draft # 0 /\ (Scenario # "queries" \/ queryState.source = "current")
            THEN LET result == GetDocument(a, A, D, "draft", 0) IN
                 IF Len(result) = 1 THEN result[1].revision = doc.draft /\ result[1].version = doc.version ELSE FALSE
            ELSE GetDocument(a, A, D, "draft", 0) = <<>>
       /\ ListRevisions(Publisher, A, D) = <<>>
       /\ \A r \in 0..2: GetDocument(Publisher, A, D, "history", r) = <<>>
       /\ \A a \in {Editor, Publisher}:
            GetDocument(a, A, D, "default", 0) = GetDocument(a, A, D, "published", 0)
       /\ \A a \in Actors:
            /\ GetDocument(a, A, D, "published", 1) = <<>>
            /\ GetDocument(a, A, D, "draft", 1) = <<>>
            /\ GetDocument(a, A, D, "history", 0) = <<>>
       /\ (Scenario # "queries" /\ opened) =>
               ListRevisions(Editor, A, D) = IF Len(doc.revisions) = 1 THEN <<1>> ELSE <<2, 1>>

CurrentSources ==
    LET current == Active(A) /\ queryState.source = "current"
        history == IF ~Active(A) THEN <<>> ELSE IF current THEN <<2, 1>> ELSE <<1>>
    IN /\ (GetEvidence(Reader, A, Source, 1) # <<>>) = current
       /\ GetEvidence(Reader, B, Source, 1) = <<>> /\ GetEvidence(Reader, A, Source, 2) = <<>>
       /\ ListRevisions(Editor, A, D) = history
       /\ \A r \in 1..2: (GetDocument(Editor, A, D, "history", r) # <<>>) = (r \in {history[i]: i \in 1..Len(history)})
       /\ \A r \in 1..2: (GetEvidence(Reader, A, D, r) # <<>>) = (r = doc.published /\ Active(A) /\ (r = 1 \/ current))
       /\ (GetDocument(Reader, A, D, "published", 0) # <<>>) = (Active(A) /\ (doc.published = 1 \/ current))

CollectionACL ==
    /\ ListCollections(Reader, A) = IF Active(A) THEN <<C, SecondCol>> ELSE <<>>
    /\ \A c \in {HiddenCol, TailCol}: GetCollection(Reader, A, c) = <<>>
    /\ (GetCollection(Editor, A, SecondCol) # <<>>) = Active(A)
    /\ ListCollections(Editor, A) = <<>>

(* Independent expectations: exact visible key sequences are given by fixture,
   not computed by PageRead, VisibleKeys, or the shared paging implementation.
   Equal-sized visible rows let this oracle use simple arithmetic; the hidden
   rows are larger than the budget and lie between and after visible rows. *)
ExpectedKeys(q) ==
    CASE q.op = "collections" -> <<C, SecondCol>>
      [] q.op = "revisions" -> IF q.who.subject = Editor THEN <<2, 1>> ELSE <<>>
      [] q.view = "draft" -> IF q.who.subject = Publisher /\ doc.draft = 2 THEN <<D>> ELSE <<>>
      [] q.view = "history" -> <<>>
      [] q.tag = "RevisionTwo" -> IF doc.published = 2 THEN <<D>> ELSE <<>>
      [] q.tag = "Local" -> <<D, OtherTagDoc>>
      [] q.tag = "Guide" -> IF q.target = C THEN <<D>> ELSE <<D, OtherCollectionDoc>>
      [] q.target = C -> <<D, OtherTagDoc>>
      [] OTHER -> <<D, OtherCollectionDoc, OtherTagDoc>>
ItemKeys(rows) == [i \in 1..Len(rows) |-> rows[i].key]
CorrectWindow(q, answer, start, expected) ==
    LET capacity == q.budget \div 2
        count == IF q.limit < capacity THEN q.limit ELSE capacity
        finish == IF start + count < Len(expected) THEN start + count ELSE Len(expected) IN
    IF q.view = "history" THEN answer = PageResult("INVALID_ARGUMENT", <<>>, NoCursor)
    ELSE IF start < Len(expected) /\ count = 0 THEN answer = PageResult("RESOURCE_EXHAUSTED", <<>>, NoCursor)
    ELSE /\ answer.status = "OK"
         /\ ItemKeys(answer.items) = SubSeq(expected, start + 1, finish)
         /\ IF finish >= Len(expected) THEN answer.cursor = NoCursor
            ELSE IF answer.cursor = NoCursor THEN FALSE ELSE answer.cursor[1].after = finish

FirstPageCorrect == step = 0 \/ CorrectWindow(attempt.q, attempt.first, 0, ExpectedKeys(attempt.q))
ExpectedStale ==
    \/ queryState.event \in RequestEvents \cup {"expiry", "policy", "archive"}
    \/ queryState.event = "version" /\ attempt.q.op = "collections"
    \/ queryState.event \in {"withdrawn", "unproven"}
       /\ (attempt.q.op = "revisions" \/ (attempt.q.op = "documents" /\ doc.published = 2))
ResumeMustReject ==
    IF step # 2 THEN TRUE ELSE
    IF ExpectedStale THEN attempt.second = PageResult("ABORTED", <<>>, NoCursor)
    ELSE CorrectWindow(attempt.q, attempt.second, Len(attempt.first.items), ExpectedKeys(attempt.q))

NoPublisherDraft == [](~(step = 1 /\ doc.draft = 2 /\ GetDocument(Publisher, A, D, "draft", 0) # <<>>
    /\ GetDocumentHead(Publisher, A, D) # <<>> /\ ListRevisions(Publisher, A, D) = <<>>
    /\ GetDocument(Editor, A, D, "history", 1) # <<>>))
NoDormantHead == [](~(doc.state = "active" /\ doc.draft = 0 /\ doc.published = 0
    /\ GetDocumentHead(Publisher, A, D) # <<>> /\ GetDocumentHead(Editor, A, D) # <<>>
    /\ GetDocumentHead(Reader, A, D) = <<>> /\ GetDocument(Reader, A, D, "published", 0) = <<>>
    /\ ListDocuments(Reader, A, "all", "published", "") = <<>>))
NoUsableEvidence == [](~(step = 1 /\ doc.published = 2 /\ GetEvidence(Reader, A, D, 2) # <<>>
    /\ GetEvidence(Reader, A, Source, 1) # <<>> /\ ListRevisions(Editor, A, D) = <<2, 1>>))
NoWithdrawnDependency == [](~(queryState.source = "withdrawn" /\ doc.published = 2
    /\ GetEvidence(Reader, A, Source, 1) = <<>> /\ GetEvidence(Reader, A, D, 2) = <<>>
    /\ GetDocument(Reader, A, D, "published", 0) = <<>> /\ GetDocument(Editor, A, D, "history", 2) = <<>>
    /\ GetDocument(Editor, A, D, "history", 1) # <<>> /\ ListRevisions(Editor, A, D) = <<1>>
    /\ ItemKeys(PageRead(RevisionRequest(EditorCtx), NoCursor).items) = <<1>>))
NoUnprovenDependency == [](~(queryState.source = "unproven" /\ doc.draft = 2
    /\ GetDocument(Publisher, A, D, "draft", 0) = <<>> /\ GetDocument(Reader, A, D, "published", 0) # <<>>
    /\ GetDocument(Editor, A, D, "history", 2) = <<>> /\ ListRevisions(Editor, A, D) = <<1>>))
NoChildOnlyRead == [](~(step = 1 /\ GetCollection(Editor, A, SecondCol) # <<>> /\ ListCollections(Editor, A) = <<>>))
SawPage(op, first, second) == IF step # 2 THEN FALSE ELSE
    attempt.q.op = op /\ attempt.second.status = "OK" /\ ItemKeys(attempt.first.items) = first
        /\ ItemKeys(attempt.second.items) = second /\ attempt.second.cursor = NoCursor
NoCollectionBytePage == [](~(SawPage("collections", <<C>>, <<SecondCol>>) /\ attempt.q.limit = 2 /\ attempt.q.budget = 2))
NoDocumentPage == [](~SawPage("documents", <<D, OtherCollectionDoc>>, <<OtherTagDoc>>))
NoRevisionPage == [](~SawPage("revisions", <<2>>, <<1>>))
ObservedFirst(q, keys) == IF step = 0 THEN FALSE ELSE
    attempt.q = q /\ attempt.first.status = "OK" /\ ItemKeys(attempt.first.items) = keys /\ attempt.first.cursor = NoCursor
NoPublisherDraftList == [](~ObservedFirst(DocumentRequest("all", "draft", "RevisionTwo", 1, 4, PublisherCtx), <<D>>))
NoPublisherHistoryDenied == [](~ObservedFirst(RevisionRequest(PublisherCtx), <<>>))
NoReaderDraftDenied == [](~ObservedFirst(DocumentRequest("all", "draft", "Guide", 1, 4, ReaderCtx), <<>>))
NoCollectionHiddenTail == [](~ObservedFirst(CollectionRequest(3, 4), <<C, SecondCol>>))
NoDocumentHiddenTail == [](~ObservedFirst(DocumentRequest("all", "published", "", 3, 6, ReaderCtx), <<D, OtherCollectionDoc, OtherTagDoc>>))
SawAbort(event) == IF step # 2 THEN FALSE ELSE
    queryState.event = event /\ attempt.first.cursor # NoCursor /\ attempt.second = PageResult("ABORTED", <<>>, NoCursor)
NoExpiredCursor == [](~SawAbort("expiry"))
NoChangedDelegation == [](~SawAbort("delegation"))
NoChangedCollectionVersion == [](~(SawAbort("version") /\ attempt.q.op = "collections"))
NoChangedHistorySources == [](~(SawAbort("withdrawn") /\ attempt.q.op = "revisions"))
NoReaderContinuesAfterDiscard == [](~(SawPage("documents", <<D, OtherCollectionDoc>>, <<OtherTagDoc>>)
    /\ queryState.event = "discard" /\ doc.draft = 0 /\ doc.published = 1))
NoRestoredCursor == [](~(SawAbort("archive") /\ Active(A) /\ kb[A].epoch = 2))

NoDirectDocumentRead == [](~(GetDocument(Direct, A, D, "published", 0) # <<>>
                              /\ ListDocuments(Direct, A, "all", "published", "") = <<D>>
                              /\ ListCollections(Direct, A) = <<>>
                              /\ ListKnowledgeBases(Direct, TRUE) = <<>>))
NoWithdrawDiscardDelete == [][~(doc.state # "deleted" /\ doc.state' = "deleted"
      /\ mutation.op = "discard" /\ doc.draft = 0 /\ doc.published = 0
      /\ doc.version = 5 /\ Len(doc.revisions) = 2)]_vars
NoDiscardPreservesPublished == [][~(doc.draft = 2 /\ doc.published = 1
      /\ doc'.draft = 0 /\ doc'.published = 1 /\ mutation'.op = "discard"
      /\ GetDocument(Direct, A, D, "published", 0) # <<>>)]_vars
NoRetiredCollection == [](collections[C].state # "deleted" \/ doc.state # "deleted"
                          \/ doc.parent # C)
NoArchivedDeletion == [](kb[A].state # "deleted")
NoRestoreRejectsOldHandles == [][~(Active(A) /\ kb[A].epoch = 2
    /\ readHandle.result = "pending" /\ readHandle'.result = "stale"
    /\ workHandle.result = "stale" /\ workHandle.epoch = 0 /\ readHandle.epoch = 0
    /\ GetDocument(Direct, A, D, "published", 0) # <<>>)]_vars
NoRestoredFreshHandles == [](~(Active(A) /\ kb[A].epoch = 2
    /\ readHandle.result = "accepted" /\ workHandle.result = "accepted"
    /\ readHandle.epoch = 2 /\ workHandle.epoch = 2))
NoArchivedMetadataOnly == [](~(kb[A].state = "archived"
    /\ GetKnowledgeBase(Admin, A) # <<>> /\ GetKnowledgeBase(Reader, A) = <<>>
    /\ ListKnowledgeBases(Admin, TRUE) = <<A, B>> /\ ListKnowledgeBases(Admin, FALSE) = <<B>>
    /\ ListCollections(Admin, A) = <<>> /\ GetDocument(Admin, A, D, "published", 0) = <<>>))
=============================================================================
