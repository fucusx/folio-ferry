------------------------------ MODULE Recovery ------------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS EventKinds, Fault
Kinds == {"Withdraw", "Delete", "Forget", "Revoke", "Disable"}
ASSUME /\ EventKinds \subseteq Kinds /\ EventKinds # {}
       /\ Fault \in {"none", "ack-before-journal", "skip-gap", "premature-open", "old-incarnation"}

VARIABLES phase, local, pending, journal, backup, cursor, proof, acknowledged, reply
ledgerState == <<phase, local, pending, journal, backup, cursor, proof, acknowledged>>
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
    /\ journal = [entries |-> [i \in Entries |-> NotRecorded], latest |-> 0, known |-> TRUE]
    /\ backup = [saved |-> FALSE, through |-> 0, restrictions |-> {}]
    /\ cursor = 0 /\ proof = "Unknown" /\ acknowledged = {} /\ reply = Quiet

\* The acknowledgement cannot outrun the independently durable restriction record.
CommitRestriction(e) ==
    /\ phase = "Primary" /\ pending = NotRecorded /\ e \notin local
    /\ local' = local \cup {e} /\ pending' = e /\ reply' = Quiet
    /\ UNCHANGED <<phase, journal, backup, cursor, proof, acknowledged>>

RecordRestriction ==
    /\ phase = "Primary" /\ pending \in EventKinds /\ ~Journaled(pending)
    /\ journal.latest + 1 \in Entries
    /\ journal' = [journal EXCEPT !.latest = @ + 1, !.entries[journal.latest + 1] = pending]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, acknowledged>>

Acknowledge ==
    /\ phase = "Primary" /\ pending \in local
    /\ Journaled(pending) \/ Fault = "ack-before-journal"
    /\ acknowledged' = acknowledged \cup {pending} /\ pending' = NotRecorded
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, journal, backup, cursor, proof>>

TakeBackup ==
    /\ phase = "Primary" /\ pending = NotRecorded /\ ~backup.saved
    /\ backup' = [saved |-> TRUE, through |-> journal.latest, restrictions |-> local]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, journal, cursor, proof, acknowledged>>

LosePrimary ==
    /\ phase = "Primary" /\ backup.saved
    /\ phase' = "Offline" /\ pending' = NotRecorded /\ reply' = Quiet
    /\ UNCHANGED <<local, journal, backup, cursor, proof, acknowledged>>

RestoreBackup ==
    /\ phase = "Offline"
    /\ phase' = "Replay" /\ local' = backup.restrictions /\ cursor' = backup.through
    /\ reply' = Quiet
    /\ UNCHANGED <<pending, journal, backup, proof, acknowledged>>

LoseRecord(i) ==
    /\ phase = "Replay" /\ i > cursor /\ journal.entries[i] # NotRecorded
    /\ journal' = [journal EXCEPT !.entries[i] = NotRecorded]
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, acknowledged>>

LoseWatermark ==
    /\ phase = "Replay" /\ journal.known /\ proof # "Verified"
    /\ journal' = [journal EXCEPT !.known = FALSE] /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, backup, cursor, proof, acknowledged>>

ReplayNext ==
    /\ phase = "Replay" /\ cursor < journal.latest /\ journal.known
    /\ LET e == journal.entries[cursor + 1] IN
       /\ e # NotRecorded \/ Fault = "skip-gap"
       /\ cursor' = cursor + 1
       /\ local' = IF e = NotRecorded THEN local ELSE local \cup {e}
    /\ reply' = Quiet
    /\ UNCHANGED <<phase, pending, journal, backup, proof, acknowledged>>

\* The adapter must have reconciled source data, live authorization and index state.
Reconcile(result) ==
    /\ phase = "Replay" /\ journal.known /\ cursor = journal.latest
    /\ proof' = result /\ reply' = Quiet
    /\ UNCHANGED <<phase, local, pending, journal, backup, cursor, acknowledged>>

Reopen ==
    /\ phase = "Replay"
    /\ (journal.known /\ cursor = journal.latest /\ proof = "Verified") \/ Fault = "premature-open"
    /\ phase' = "Recovered" /\ reply' = Quiet
    /\ UNCHANGED <<local, pending, journal, backup, cursor, proof, acknowledged>>

Use(surface, e, era) ==
    /\ reply' = Outcome(surface, e, era,
             Serving /\ e \notin local /\ (era = Incarnation \/ Fault = "old-incarnation"))
    /\ UNCHANGED ledgerState

Next ==
    \/ \E e \in EventKinds : CommitRestriction(e)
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
                    latest : 0..Cardinality(EventKinds), known : BOOLEAN]
    /\ backup \in [saved : BOOLEAN, through : 0..Cardinality(EventKinds), restrictions : SUBSET EventKinds]
    /\ cursor \in 0..journal.latest /\ proof \in {"Unknown", "Verified", "Conflict"}
    /\ acknowledged \subseteq EventKinds

AckHasIndependentRecord ==
    [][\A e \in acknowledged' \ acknowledged :
        e \in local /\ Journaled(e) /\ journal.known]_vars

ServingPreservesAcknowledged == Serving => acknowledged \subseteq local

\* An externally rechecked index cannot prove an omitted journal slot.
CompleteRecovery ==
    [][phase # "Recovered" /\ phase' = "Recovered" =>
         /\ journal.known /\ proof = "Verified" /\ cursor = journal.latest
         /\ \A i \in (backup.through + 1)..journal.latest : journal.entries[i] # NotRecorded
         /\ backup.restrictions \cup Prefix(cursor) \subseteq local]_vars

CurrentServingIncarnation ==
    [][reply'.allowed => Serving /\ reply'.era = Incarnation
         /\ reply'.item \notin (acknowledged \cup local)]_vars

NoRecoveredRestriction == [](~(phase = "Recovered" /\ acknowledged # {}
                                /\ backup.restrictions # acknowledged))
NoRecoveredHistoricalDenial ==
    [][~(phase = "Recovered" /\ "Forget" \in acknowledged
         /\ reply'.item = "Forget" /\ reply'.surface = "History" /\ ~reply'.allowed)]_vars
=============================================================================
