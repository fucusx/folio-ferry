------------------------------ MODULE Recovery ------------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS EventKinds, Fault
Kinds == {"Withdraw", "Delete", "Forget", "Revoke", "Disable"}
ASSUME /\ EventKinds \subseteq Kinds /\ EventKinds # {}
       /\ Fault \in {"none", "ack-before-journal", "skip-gap", "premature-open", "old-incarnation",
                    "commit-without-intent", "ignore-outstanding-intent"}

\* committed is history for the checker, not an input to any recovery decision.
VARIABLES phase, local, pending, journal, backup, cursor, proof, committed, acknowledged, reply
ledgerState == <<phase, local, pending, journal, backup, cursor, proof, committed, acknowledged>>
vars == <<ledgerState, reply>>

\* Each kind represents one restriction on a different synthetic resource/capability.
Entries == 1..Cardinality(EventKinds)
NotRecorded == "None"
Surfaces == {"Direct", "Cache", "Graph", "History", "Model", "Worker"}
Outcome(surface, item, era, allowed) ==
    [surface |-> surface, item |-> item, era |-> era, allowed |-> allowed]
Quiet == Outcome("None", NotRecorded, 0, FALSE)
Serving == phase \in {"Primary", "Recovered"}
Incarnation == IF phase = "Primary" THEN 1 ELSE 2
Journaled(e) == \E i \in 1..journal.latest : journal.entries[i] = e
Prefix(n) == {journal.entries[i] : i \in 1..n} \ {NotRecorded}

Init ==
    /\ phase = "Primary" /\ local = {} /\ pending = NotRecorded
    /\ journal = [entries |-> [i \in Entries |-> NotRecorded], latest |-> 0, known |-> TRUE,
                  intent |-> NotRecorded]
    /\ backup = [saved |-> FALSE, through |-> 0, restrictions |-> {}]
    /\ cursor = 0 /\ proof = "Unknown" /\ committed = {} /\ acknowledged = {} /\ reply = Quiet

\* The intent survives primary loss. Its presence cannot prove whether the
\* corresponding local commit took effect; reopening requires resolution.
PrepareRestriction(e) ==
    /\ phase = "Primary" /\ pending = NotRecorded /\ journal.intent = NotRecorded /\ e \notin local
    /\ journal' = [journal EXCEPT !.intent = e] /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, committed, acknowledged>>

CommitRestriction(e) ==
    /\ phase = "Primary" /\ pending = NotRecorded /\ e \notin local
    /\ journal.intent = e \/ Fault = "commit-without-intent"
    /\ local' = local \cup {e} /\ committed' = committed \cup {e} /\ pending' = e /\ reply' = Quiet
    /\ UNCHANGED <<phase, journal, backup, cursor, proof, acknowledged>>

RecordRestriction ==
    /\ phase = "Primary" /\ pending \in EventKinds /\ journal.intent = pending /\ ~Journaled(pending)
    /\ journal.latest + 1 \in Entries
    /\ journal' = [journal EXCEPT !.latest = @ + 1, !.entries[journal.latest + 1] = pending,
                                  !.intent = NotRecorded]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, committed, acknowledged>>

Acknowledge ==
    /\ phase = "Primary" /\ pending \in local
    /\ Journaled(pending) \/ Fault = "ack-before-journal"
    /\ acknowledged' = acknowledged \cup {pending} /\ pending' = NotRecorded
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, journal, backup, cursor, proof, committed>>

TakeBackup ==
    /\ phase = "Primary" /\ pending = NotRecorded /\ journal.intent = NotRecorded /\ ~backup.saved
    /\ backup' = [saved |-> TRUE, through |-> journal.latest, restrictions |-> local]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, journal, cursor, proof, committed, acknowledged>>

LosePrimary ==
    /\ phase = "Primary" /\ backup.saved
    /\ phase' = "Offline" /\ pending' = NotRecorded /\ reply' = Quiet
    /\ UNCHANGED <<local, journal, backup, cursor, proof, committed, acknowledged>>

RestoreBackup ==
    /\ phase = "Offline"
    /\ phase' = "Replay" /\ local' = backup.restrictions /\ cursor' = backup.through
    /\ reply' = Quiet
    /\ UNCHANGED <<pending, journal, backup, proof, committed, acknowledged>>

LoseRecord(i) ==
    /\ phase = "Replay" /\ i > cursor /\ journal.entries[i] # NotRecorded
    /\ journal' = [journal EXCEPT !.entries[i] = NotRecorded]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, committed, acknowledged>>

LoseWatermark ==
    /\ phase = "Replay" /\ journal.known /\ proof # "Verified"
    /\ journal' = [journal EXCEPT !.known = FALSE] /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, committed, acknowledged>>

ReplayNext ==
    /\ phase = "Replay" /\ cursor < journal.latest /\ journal.known
    /\ LET e == journal.entries[cursor + 1] IN
       /\ e # NotRecorded \/ Fault = "skip-gap"
       /\ cursor' = cursor + 1
       /\ local' = IF e = NotRecorded THEN local ELSE local \cup {e}
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, pending, journal, backup, proof, committed, acknowledged>>

\* The adapter must have reconciled source data, live authorization and index state.
Reconcile(result) ==
    /\ phase = "Replay" /\ journal.known /\ cursor = journal.latest
    /\ proof' = result /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, journal, backup, cursor, committed, acknowledged>>

Reopen ==
    /\ phase = "Replay"
    /\ \/ /\ journal.known /\ cursor = journal.latest /\ proof = "Verified"
          /\ (journal.intent = NotRecorded \/ Fault = "ignore-outstanding-intent")
       \/ Fault = "premature-open"
    /\ phase' = "Recovered" /\ reply' = Quiet
    /\ UNCHANGED <<local, pending, journal, backup, cursor, proof, committed, acknowledged>>

Use(surface, e, era) ==
    /\ reply' = Outcome(surface, e, era,
             Serving /\ e \notin local /\ (era = Incarnation \/ Fault = "old-incarnation"))
    /\ UNCHANGED ledgerState

Next ==
    \/ \E e \in EventKinds : PrepareRestriction(e) \/ CommitRestriction(e)
    \/ RecordRestriction \/ Acknowledge \/ TakeBackup \/ LosePrimary \/ RestoreBackup
    \/ LoseWatermark \/ \E i \in Entries : LoseRecord(i)
    \/ ReplayNext \/ \E r \in {"Verified", "Conflict"} : Reconcile(r)
    \/ Reopen
    \/ \E s \in Surfaces, e \in EventKinds, era \in 1..Incarnation : Use(s, e, era)

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"Primary", "Offline", "Replay", "Recovered"}
    /\ local \subseteq EventKinds /\ pending \in EventKinds \cup {NotRecorded}
    /\ journal \in [entries : [Entries -> EventKinds \cup {NotRecorded}],
                    latest : 0..Cardinality(EventKinds), known : BOOLEAN, intent : EventKinds \cup {NotRecorded}]
    /\ backup \in [saved : BOOLEAN, through : 0..Cardinality(EventKinds), restrictions : SUBSET EventKinds]
    /\ cursor \in 0..journal.latest /\ proof \in {"Unknown", "Verified", "Conflict"}
    /\ acknowledged \subseteq committed /\ committed \subseteq EventKinds

CommitHasIndependentIntent == [][\A e \in committed' \ committed :
    journal.intent = e /\ e \in local']_vars
AckHasIndependentRecord ==
    [][\A e \in acknowledged' \ acknowledged :
        e \in local /\ Journaled(e) /\ journal.known]_vars

ServingPreservesAcknowledged == Serving => acknowledged \subseteq local

\* An externally rechecked index cannot prove an omitted journal slot.
CompleteRecovery ==
    [][phase # "Recovered" /\ phase' = "Recovered" =>
         /\ journal.known /\ proof = "Verified" /\ cursor = journal.latest /\ journal.intent = NotRecorded
         /\ \A i \in (backup.through + 1)..journal.latest : journal.entries[i] # NotRecorded
         /\ committed \cup backup.restrictions \cup Prefix(cursor) \subseteq local]_vars

CurrentServingIncarnation ==
    [][reply'.allowed => Serving /\ reply'.era = Incarnation
         /\ reply'.item \notin (committed \cup local)]_vars

NoRecoveredRestriction == [](~(phase = "Recovered" /\ acknowledged # {}
                                /\ backup.restrictions # acknowledged))
NoRecoveredHistoricalDenial ==
    [][~(phase = "Recovered" /\ "Forget" \in acknowledged
         /\ reply'.item = "Forget" /\ reply'.surface = "History" /\ ~reply'.allowed)]_vars
NoUnacknowledgedForgetDenied ==
    [][~(phase = "Recovered" /\ "Forget" \in committed \ acknowledged /\ "Forget" \notin backup.restrictions
         /\ reply'.item = "Forget" /\ reply'.surface = "History" /\ ~reply'.allowed)]_vars
NoUnresolvedForgetRemainsClosed ==
    [](~(phase = "Replay" /\ cursor = journal.latest /\ proof = "Verified" /\ journal.intent = "Forget"
         /\ "Forget" \in committed \ local /\ ~ENABLED Reopen))
=============================================================================
