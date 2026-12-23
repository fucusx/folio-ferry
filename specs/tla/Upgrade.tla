------------------------------ MODULE Upgrade -------------------------------
EXTENDS Naturals

CONSTANT Fault
ASSUME Fault \in {"none", "downgrade", "old-commit", "reuse-tag", "unverified-readers",
                 "early-cleanup", "lost-writes", "compatible-legacy-fence", "compatible-old-epoch"}

VARIABLES deploy, nextSeq, job, tag1
vars == <<deploy, nextSeq, job, tag1>>

NoJob == [stage |-> "Empty", format |-> 0, writer |-> 0, epoch |-> 0]
Epochs == 1..3
Writers == {1, 2}
Init ==
    /\ deploy = [schema |-> "Old", reader |-> FALSE, compatibleRead |-> FALSE,
                  writer |-> 1, permitOld |-> TRUE, epoch |-> 1, newOnly |-> FALSE,
                  retirementProof |-> FALSE]
    /\ tag1 = "LegacyField" /\ job = NoJob /\ nextSeq = 0

ExpandSchema ==
    /\ deploy.schema = "Old"
    /\ deploy' = [deploy EXCEPT !.schema = "Expanded"]
    /\ UNCHANGED <<nextSeq, job, tag1>>

\* A binary is staged as a reader first. Validation is from a trusted comparison.
StageReader ==
    /\ deploy.schema = "Expanded" /\ ~deploy.reader
    /\ deploy' = [deploy EXCEPT !.reader = TRUE]
    /\ UNCHANGED <<nextSeq, job, tag1>>

ValidateReader ==
    /\ deploy.reader /\ ~deploy.compatibleRead /\ deploy.schema = "Expanded"
    /\ deploy' = [deploy EXCEPT !.compatibleRead = TRUE]
    /\ UNCHANGED <<nextSeq, job, tag1>>

FenceLegacyWorkers ==
    /\ deploy.schema = "Expanded" /\ deploy.writer = 1 /\ deploy.permitOld
    /\ deploy' = [deploy EXCEPT !.permitOld = FALSE]
    /\ UNCHANGED <<nextSeq, job, tag1>>

RouteNewWriter ==
    /\ deploy.schema = "Expanded" /\ deploy.writer = 1 /\ ~deploy.permitOld
    /\ deploy.epoch < 3
    /\ (deploy.reader /\ deploy.compatibleRead) \/ Fault = "unverified-readers"
    /\ deploy' = [deploy EXCEPT !.writer = 2, !.epoch = @ + 1]
    /\ UNCHANGED <<nextSeq, job, tag1>>

\* The first state not understood by v1 is durable; rollback is no longer safe.
CommitNewFormat ==
    /\ deploy.writer = 2 /\ ~deploy.newOnly /\ nextSeq < 2
    /\ deploy' = [deploy EXCEPT !.newOnly = TRUE]
    /\ nextSeq' = nextSeq + 1
    /\ UNCHANGED <<job, tag1>>

\* A compatible payload still comes from a specific writer incarnation.
WriteCompatible(writer, epoch) ==
    /\ nextSeq < 2 /\ writer = deploy.writer
    /\ (epoch = deploy.epoch \/ Fault = "compatible-old-epoch")
    /\ (writer # 1 \/ deploy.permitOld \/ Fault = "compatible-legacy-fence")
    /\ nextSeq' = nextSeq + 1
    /\ UNCHANGED <<deploy, job, tag1>>

RollbackWriter ==
    /\ deploy.writer = 2 /\ deploy.schema = "Expanded" /\ deploy.epoch < 3
    /\ ( ~deploy.newOnly /\ job.format # 2) \/ Fault = "downgrade"
    /\ deploy' = [deploy EXCEPT !.writer = 1, !.epoch = @ + 1, !.permitOld = TRUE]
    /\ nextSeq' = IF Fault = "lost-writes" THEN 0 ELSE nextSeq
    /\ UNCHANGED <<job, tag1>>

Enqueue ==
    /\ job = NoJob
    /\ job' = [NoJob EXCEPT !.stage = "Queued", !.format = IF deploy.newOnly THEN 2 ELSE 1]
    /\ UNCHANGED <<deploy, nextSeq, tag1>>

Acquire(v) ==
    /\ job.stage = "Queued" /\ v >= job.format /\ v = deploy.writer
    /\ v = 1 => deploy.permitOld
    /\ job' = [job EXCEPT !.stage = "Running", !.writer = v, !.epoch = deploy.epoch]
    /\ UNCHANGED <<deploy, nextSeq, tag1>>

CommitWorker ==
    /\ job.stage = "Running" /\ nextSeq < 2
    /\ (job.writer = deploy.writer /\ job.epoch = deploy.epoch
         /\ (job.writer = 1 => deploy.permitOld)) \/ Fault = "old-commit"
    /\ job' = [job EXCEPT !.stage = "Done"] /\ nextSeq' = nextSeq + 1
    /\ UNCHANGED <<deploy, tag1>>

ReleaseStaleLease ==
    /\ job.stage = "Running"
    /\ job.epoch # deploy.epoch \/ (job.writer = 1 /\ ~deploy.permitOld)
    /\ job' = [job EXCEPT !.stage = "Queued", !.writer = 0, !.epoch = 0]
    /\ UNCHANGED <<deploy, nextSeq, tag1>>

\* The host observes the rollback window, backfill verification and drained legacy readers.
ConfirmRetirement ==
    /\ deploy.writer = 2 /\ deploy.schema = "Expanded" /\ deploy.newOnly
    /\ ~deploy.retirementProof
    /\ deploy' = [deploy EXCEPT !.retirementProof = TRUE]
    /\ UNCHANGED <<nextSeq, job, tag1>>

RetireLegacy ==
    /\ deploy.writer = 2 /\ deploy.schema = "Expanded" /\ deploy.newOnly
    /\ job.stage # "Running" /\ ~deploy.permitOld
    /\ (deploy.retirementProof /\ (job.format = 1 => job.stage = "Done")) \/ Fault = "early-cleanup"
    /\ deploy' = [deploy EXCEPT !.schema = "NewOnly"]
    /\ tag1' = IF Fault = "reuse-tag" THEN "OtherField" ELSE "Reserved"
    /\ UNCHANGED <<job, nextSeq>>

Next ==
    \/ ExpandSchema \/ StageReader \/ ValidateReader \/ FenceLegacyWorkers \/ RouteNewWriter
    \/ CommitNewFormat \/ RollbackWriter \/ ConfirmRetirement \/ RetireLegacy
    \/ \E writer \in Writers, epoch \in 1..deploy.epoch : WriteCompatible(writer, epoch)
    \/ Enqueue \/ \E v \in Writers : Acquire(v)
    \/ ReleaseStaleLease \/ CommitWorker

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ deploy \in [schema : {"Old", "Expanded", "NewOnly"}, reader : BOOLEAN,
                   compatibleRead : BOOLEAN, writer : Writers, permitOld : BOOLEAN,
                   epoch : Epochs, newOnly : BOOLEAN, retirementProof : BOOLEAN]
    /\ nextSeq \in 0..2
    /\ job \in [stage : {"Empty", "Queued", "Running", "Done"},
                format : {0, 1, 2}, writer : {0, 1, 2}, epoch : {0} \cup Epochs]
    /\ tag1 \in {"LegacyField", "Reserved", "OtherField"}

VersionSafeWriter ==
    /\ deploy.writer = 2 => deploy.reader /\ deploy.compatibleRead /\ ~deploy.permitOld
    /\ deploy.newOnly => deploy.writer = 2
    /\ job.format = 2 => deploy.writer = 2

ReservedTagsNeverReused == tag1 = (IF deploy.schema = "NewOnly" THEN "Reserved" ELSE "LegacyField")

CleanUpAfterDrain == deploy.schema = "NewOnly" =>
    deploy.retirementProof /\ (job.format = 1 => job.stage = "Done")

OldLeasesCannotCommit ==
    [][job.stage = "Running" /\ job'.stage = "Done" =>
         /\ job.writer = deploy.writer /\ job.writer >= job.format
         /\ job.epoch = deploy.epoch /\ (job.writer = 1 => deploy.permitOld)]_vars

RollbackDoesNotDropWrites == [][nextSeq' >= nextSeq /\ (deploy.newOnly => deploy'.newOnly)]_vars

CompatibleWritesUseCurrentWriter == [][\A writer \in Writers, epoch \in 1..deploy.epoch :
    WriteCompatible(writer, epoch) =>
        writer = deploy.writer /\ epoch = deploy.epoch /\ (writer # 1 \/ deploy.permitOld)]_vars
NoFencedLegacyCompatibleWrite == [](~(deploy.schema = "Expanded" /\ deploy.writer = 1 /\ ~deploy.permitOld
    /\ nextSeq < 2 /\ ~ENABLED WriteCompatible(1, deploy.epoch)))
NoCompatibleWriteAfterRollback == [][~(deploy.epoch = 3 /\ deploy.writer = 1 /\ deploy.permitOld
    /\ ~ENABLED WriteCompatible(1, 1) /\ WriteCompatible(1, 3))]_vars

NoSafeRollback == [](~(deploy.epoch = 3 /\ deploy.writer = 1 /\ nextSeq # 0))
NoNewWorkerCommit == [](~(job.stage = "Done" /\ job.format = 2 /\ job.writer = 2))
NoLegacyRetirement == [](deploy.schema # "NewOnly")
=============================================================================
