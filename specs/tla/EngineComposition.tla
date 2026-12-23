------------------------- MODULE EngineComposition -------------------------
EXTENDS Naturals

CONSTANTS Mode, Fault
ASSUME /\ Mode \in {"Library", "Personal", "Model"}
       /\ Fault \in {"none", "stale-proof", "old-cache-generation", "ignore-forget",
                     "late-model-result", "skip-policy-epoch", "stale-wiki", "lost-source"}

VARIABLES authority, gate, active, candidate, request, decision
engine == <<authority, gate, active, candidate, request>>
vars == <<engine, decision>>

\* Source revision 1 has a manually editable Wiki and a linked personal fact.
\* In each configuration only one output/physical layout is being changed.
InitialRows == [source |-> TRUE, item |-> 1, seq |-> 0]
NoProof == [rows |-> InitialRows, from |-> 0, epoch |-> 0]
NoCandidate == [phase |-> "Absent", proof |-> NoProof]
NoRequest == [phase |-> "Idle", item |-> 0, physical |-> 0, epoch |-> 0, fence |-> 0]
NoDecision == [action |-> "None", accepted |-> FALSE]
Result(action, accepted) == [action |-> action, accepted |-> accepted]

Init ==
    /\ authority = [published |-> TRUE, wikiVersion |-> 1, forgotten |-> FALSE,
                     contentSeq |-> 0, memorySeq |-> 0, external |-> TRUE, modelFence |-> 1]
    /\ gate = [phase |-> "Open", epoch |-> 0, allowed |-> TRUE]
    /\ active = [physical |-> 1, rows |-> InitialRows]
    /\ candidate = NoCandidate /\ request = NoRequest /\ decision = NoDecision

Live == gate.phase = "Open" /\ gate.allowed
CurrentRows ==
    IF Mode = "Personal"
    THEN [source |-> authority.published, item |-> IF authority.forgotten THEN 0 ELSE 1,
          seq |-> authority.memorySeq]
    ELSE [source |-> authority.published, item |-> authority.wikiVersion, seq |-> authority.contentSeq]

Withdraw ==
    /\ Live /\ authority.published
    /\ authority' = [authority EXCEPT !.published = FALSE, !.contentSeq = @ + 1]
    /\ decision' = NoDecision
    /\ UNCHANGED <<gate, active, candidate, request>>

\* A manual edit changes the library's delta watermark without changing the publication.
EditWiki ==
    /\ Mode = "Library" /\ Live /\ authority.published /\ authority.wikiVersion = 1
    /\ authority' = [authority EXCEPT !.wikiVersion = 2, !.contentSeq = @ + 1]
    /\ active' = [active EXCEPT !.rows.item = 2, !.rows.seq = authority.contentSeq + 1]
    /\ decision' = NoDecision
    /\ UNCHANGED <<gate, candidate, request>>

Forget ==
    /\ Mode = "Personal" /\ ~authority.forgotten
    /\ authority' = [authority EXCEPT !.forgotten = TRUE, !.memorySeq = @ + 1]
    /\ decision' = NoDecision
    /\ UNCHANGED <<gate, active, candidate, request>>

CloseForChange ==
    /\ gate.phase = "Open" /\ gate.epoch = 0
    /\ gate' = [gate EXCEPT !.phase = "Closed", !.epoch = 1]
    /\ decision' = NoDecision
    /\ UNCHANGED <<authority, active, candidate, request>>

ConfirmAndReopen(allow) ==
    /\ gate.phase = "Closed"
    /\ gate' = [gate EXCEPT !.phase = "Open", !.allowed = allow]
    /\ decision' = NoDecision
    /\ UNCHANGED <<authority, active, candidate, request>>

StopModel ==
    /\ Mode = "Model" /\ authority.external
    /\ authority' = [authority EXCEPT !.external = FALSE]
    /\ decision' = NoDecision
    /\ UNCHANGED <<gate, active, candidate, request>>

ReplaceModelWorker ==
    /\ Mode = "Model" /\ authority.modelFence = 1
    /\ authority' = [authority EXCEPT !.modelFence = 2]
    /\ decision' = NoDecision
    /\ UNCHANGED <<gate, active, candidate, request>>

FreshProof == [rows |-> CurrentRows, from |-> active.physical, epoch |-> gate.epoch]

\* CatchUp abstracts replay of a proven prefix. Contiguity and physical readiness
\* belong to Migration/MemoryIndex; this composition compares the proof with live state.
CatchUp ==
    /\ Mode # "Model" /\ Live /\ active.physical = 1
    /\ candidate' = [phase |-> "Applied", proof |-> FreshProof]
    /\ decision' = NoDecision
    /\ UNCHANGED <<authority, gate, active, request>>

VerifyCandidate ==
    /\ candidate.phase = "Applied" /\ Live /\ candidate.proof = FreshProof
    /\ candidate' = [candidate EXCEPT !.phase = "Verified"]
    /\ decision' = NoDecision
    /\ UNCHANGED <<authority, gate, active, request>>

Switch ==
    /\ candidate.phase = "Verified" /\ Live /\ active.physical = 1
    /\ candidate.proof.epoch = gate.epoch
    /\ candidate.proof.rows = CurrentRows \/ Fault = "stale-proof"
    /\ active' = [physical |-> 2, rows |-> candidate.proof.rows]
    /\ candidate' = [candidate EXCEPT !.phase = "Active"]
    /\ decision' = Result("Switch", TRUE)
    /\ UNCHANGED <<authority, gate, request>>

PinPayload ==
    /\ request = NoRequest /\ Live
    /\ active.rows.source /\ active.rows.item # 0
    /\ request' = [phase |-> "Pinned", item |-> active.rows.item, physical |-> active.physical,
                   epoch |-> gate.epoch, fence |-> authority.modelFence]
    /\ decision' = NoDecision
    /\ UNCHANGED <<authority, gate, active, candidate>>

PayloadStillEligible ==
    /\ Live /\ (authority.published \/ Fault = "lost-source")
    /\ request.epoch = gate.epoch \/ Fault = "skip-policy-epoch"
    /\ request.physical = active.physical \/ Fault = "old-cache-generation"
    /\ Mode = "Library" => (request.item = authority.wikiVersion \/ Fault = "stale-wiki")
    /\ Mode = "Personal" => (~authority.forgotten \/ Fault = "ignore-forget")

CompleteRead ==
    /\ Mode # "Model" /\ request.phase = "Pinned"
    /\ decision' = Result("Read", PayloadStillEligible) /\ request' = NoRequest
    /\ UNCHANGED <<authority, gate, active, candidate>>

SendModel ==
    /\ Mode = "Model" /\ request.phase = "Pinned"
    /\ LET ok == PayloadStillEligible /\ authority.external /\ request.fence = authority.modelFence IN
       /\ decision' = Result("Send", ok)
       /\ request' = IF ok THEN [request EXCEPT !.phase = "Sent"] ELSE NoRequest
    /\ UNCHANGED <<authority, gate, active, candidate>>

ConsumeModel ==
    /\ Mode = "Model" /\ request.phase = "Sent"
    /\ decision' = Result("Consume", PayloadStillEligible /\ request.fence = authority.modelFence
                                     /\ (authority.external \/ Fault = "late-model-result"))
    /\ request' = NoRequest
    /\ UNCHANGED <<authority, gate, active, candidate>>

Next ==
    \/ Withdraw \/ EditWiki \/ Forget \/ CloseForChange
    \/ \E allow \in BOOLEAN : ConfirmAndReopen(allow)
    \/ StopModel \/ ReplaceModelWorker
    \/ CatchUp \/ VerifyCandidate \/ Switch
    \/ PinPayload \/ CompleteRead \/ SendModel \/ ConsumeModel

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ authority \in [published : BOOLEAN, wikiVersion : 1..2, forgotten : BOOLEAN,
                     contentSeq : 0..2, memorySeq : 0..1, external : BOOLEAN, modelFence : 1..2]
    /\ gate \in [phase : {"Open", "Closed"}, epoch : 0..1, allowed : BOOLEAN]
    /\ LET Rows == [source : BOOLEAN, item : 0..2, seq : 0..2] IN
       /\ active \in [physical : 1..2, rows : Rows]
       /\ candidate \in [phase : {"Absent", "Applied", "Verified", "Active"},
                          proof : [rows : Rows, from : 0..2, epoch : 0..1]]
    /\ request \in [phase : {"Idle", "Pinned", "Sent"}, item : 0..2,
                    physical : 0..2, epoch : 0..1, fence : 0..2]

VerifiedCutoverOnly ==
    [][active.physical' # active.physical =>
       /\ candidate.phase = "Verified" /\ candidate.proof.from = active.physical
       /\ gate.phase = "Open" /\ gate.allowed /\ candidate.proof.epoch = gate.epoch
       /\ active'.rows.source = authority.published
       /\ IF Mode = "Library"
          THEN active'.rows.item = authority.wikiVersion /\ active'.rows.seq = authority.contentSeq
          ELSE /\ active'.rows.item = (IF authority.forgotten THEN 0 ELSE 1)
               /\ active'.rows.seq = authority.memorySeq]_vars

ReleasedPayloadStillEligible ==
    [][decision'.accepted /\ decision'.action \in {"Read", "Send", "Consume"} =>
       /\ authority.published /\ gate.phase = "Open" /\ gate.allowed
       /\ request.epoch = gate.epoch /\ request.physical = active.physical
       /\ Mode = "Library" => request.item = authority.wikiVersion
       /\ Mode = "Personal" => ~authority.forgotten
       /\ decision'.action \in {"Send", "Consume"} =>
              authority.external /\ request.fence = authority.modelFence]_vars

NoEditedWikiAfterCutover ==
    [][~(decision' = Result("Read", TRUE) /\ active.physical = 2 /\ request.item = 2)]_vars
NoForgottenCacheDenialAfterCutover ==
    [][~(authority.forgotten /\ active.physical = 2 /\ active.rows.item = 0
         /\ authority.published /\ Live /\ request.physical = 1
         /\ decision' = Result("Read", FALSE))]_vars
NoAcceptedModelResult == [][decision' # Result("Consume", TRUE)]_vars
NoLateResultDeniedAfterDisable ==
    [][~(~authority.external /\ request.phase = "Sent" /\ decision' = Result("Consume", FALSE))]_vars
NoWithdrawnWikiDenied ==
    [][~(~authority.published /\ Live /\ request.physical = active.physical
         /\ request.item = authority.wikiVersion /\ request.epoch = gate.epoch
         /\ decision' = Result("Read", FALSE))]_vars
=============================================================================
