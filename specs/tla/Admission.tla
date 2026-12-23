----------------------------- MODULE Admission ------------------------------
EXTENDS Naturals

CONSTANT Fault
ASSUME Fault \in {"none", "connection-identity", "allow-self-asserted", "extend-deadline",
                 "invalid-envelope", "public-current-version", "oversized-ok"}

VARIABLES session, request, admitted, reply
state == <<session, request, admitted>>
vars == <<state, reply>>

Entrypoints == {"Embedded", "UDS", "gRPC", "MCP"}
Parties == {"editor", "reader"}
None == "None"
NoRequest == [entry |-> None, hostActor |-> None, hint |-> None,
              trusted |-> FALSE, audience |-> FALSE, envelope |-> FALSE, deadline |-> 0]
NoAdmission == [status |-> None, actor |-> None, deadline |-> 0]
NoReply == [code |-> None, actor |-> None, version |-> 0, units |-> 0]

Init == /\ session = [cached |-> "editor", budget |-> 1]
        /\ request = NoRequest /\ admitted = NoAdmission /\ reply = NoReply

Receive(entry, actor, option) ==
    /\ request = NoRequest /\ admitted = NoAdmission
    /\ request' = [entry |-> entry, hostActor |-> actor,
            hint |-> IF option = "SelfAsserted" THEN "editor" ELSE None,
            trusted |-> option # "Unverified" /\ option # "SelfAsserted",
            audience |-> option # "WrongAudience", envelope |-> option # "InvalidEnvelope",
            deadline |-> IF option = "Long" THEN 2 ELSE IF option = "Expired" THEN 0 ELSE 1]
    /\ reply' = NoReply
    /\ UNCHANGED <<session, admitted>>

\* Transport proof has already been evaluated by the host for this request, not this socket.
HasVerifiedIdentity == request.trusted /\ request.audience /\ request.hostActor \in Parties
BoundDeadline == IF request.deadline < session.budget THEN request.deadline ELSE session.budget
Admit ==
    /\ request # NoRequest /\ admitted = NoAdmission
    /\ LET ok == HasVerifiedIdentity \/ (Fault = "allow-self-asserted" /\ request.hint \in Parties)
           actor == IF Fault = "connection-identity" THEN session.cached
                    ELSE IF HasVerifiedIdentity THEN request.hostActor ELSE request.hint
           until == IF Fault = "extend-deadline" THEN request.deadline ELSE BoundDeadline
           status == CASE ~ok -> "Unauthenticated"
                       [] until = 0 -> "DeadlineExceeded"
                       [] ~request.envelope /\ Fault # "invalid-envelope" -> "InvalidArgument"
                       [] OTHER -> "OK"
       IN admitted' = [status |-> status, actor |-> IF status = "OK" THEN actor ELSE None,
                       deadline |-> IF status = "OK" THEN until ELSE 0]
    /\ reply' = NoReply
    /\ UNCHANGED <<session, request>>

\* Output sorts below domain authorization. Metadata visibility does not follow read permission.
Respond(shape) ==
    /\ admitted # NoAdmission
    /\ LET out == CASE admitted.status # "OK" -> admitted.status
                       [] shape = "Hidden" -> "NotFound"
                       [] shape = "Conflict" -> "Aborted"
                       [] shape = "Oversize" /\ Fault # "oversized-ok" -> "Exhausted"
                       [] OTHER -> "OK"
           meta == IF admitted.status = "OK" /\ shape = "Conflict" /\
                       (admitted.actor = "editor" \/ Fault = "public-current-version") THEN 2 ELSE 0
       IN reply' = [code |-> out, actor |-> admitted.actor, version |-> meta,
                    units |-> IF out = "OK" THEN IF shape = "Oversize" THEN 3 ELSE 1 ELSE 0]
    /\ request' = NoRequest /\ admitted' = NoAdmission
    /\ UNCHANGED session

Next ==
    \/ \E e \in Entrypoints, a \in Parties,
          o \in {"Normal", "SelfAsserted", "Unverified", "WrongAudience", "Long", "Expired",
                 "InvalidEnvelope"} : Receive(e, a, o)
    \/ Admit
    \/ \E s \in {"Normal", "Hidden", "Conflict", "Oversize"} : Respond(s)

Spec == Init /\ [][Next]_vars

AdmissionIsRequestBound == admitted.status = "OK" =>
    HasVerifiedIdentity /\ request.envelope /\ admitted.actor = request.hostActor
        /\ admitted.deadline = BoundDeadline /\ admitted.deadline # 0

PublicOutputBoundaries == [][reply'.code # None =>
    /\ reply'.units <= 2
    /\ reply'.version # 0 => admitted.actor = "editor" /\ admitted.status = "OK"
    /\ admitted.status # "OK" => reply'.code = admitted.status /\ reply'.units = 0]_vars

NoUDSPeerChanges == [](~(request.entry = "UDS" /\ session.cached # admitted.actor /\ admitted.status = "OK"))
NoRedactedReaderConflict ==
    [][~(request.entry = "gRPC" /\ admitted.actor = "reader" /\ reply'.code = "Aborted" /\ reply'.version = 0)]_vars
NoOversizedObjectDenial == [][reply'.code # "Exhausted"]_vars
NoExpiredRequestDenial == [][reply'.code # "DeadlineExceeded"]_vars
=============================================================================
