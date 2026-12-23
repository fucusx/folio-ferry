------------------------------ MODULE SearchSource ------------------------------
EXTENDS Naturals, Sequences

(* Frozen normalized Unicode scalars and their UTF-8 widths are adapter inputs.
   Excerpts are sequences of run slices, not newly allocated UTF-8 strings. *)
Run(cp, width, count) == [cp |-> cp, width |-> width, count |-> count]
Frozen(ref) ==
    IF ref.doc = "long" THEN <<Run(65, 1, 32769)>>
    ELSE <<Run(IF ref.rev = 1 THEN 65 ELSE 66, 1, 1), Run(233, 2, 1),
           Run(20013, 3, 1), Run(128512, 4, 1), Run(33, 1, 1)>>

RECURSIVE End(_, _)
End(runs, i) == IF i = 0 THEN 0 ELSE End(runs, i - 1) + runs[i].width * runs[i].count
RunAt(runs, byte) == CHOOSE i \in DOMAIN runs : End(runs, i - 1) <= byte /\ byte <= End(runs, i)
AlignDown(runs, byte) ==
    LET i == RunAt(runs, byte)
        start == End(runs, i - 1)
    IN byte - ((byte - start) % runs[i].width)
ValidSpan(ref, span) == IF Len(span) = 2 THEN
    LET runs == Frozen(ref) IN
    IF 0 <= span[1] /\ span[1] < span[2] /\ span[2] <= End(runs, Len(runs))
    THEN AlignDown(runs, span[1]) = span[1] /\ AlignDown(runs, span[2]) = span[2]
    ELSE FALSE
    ELSE FALSE

Min(a, b) == IF a < b THEN a ELSE b
Max(a, b) == IF a > b THEN a ELSE b
Narrow(ref, span, budget) == <<span[1], AlignDown(Frozen(ref), Min(span[2], span[1] + budget))>>
ReadSpan(ref, span) ==
    LET runs == Frozen(ref)
        slice == [i \in DOMAIN runs |->
            LET overlap == Max(0, Min(End(runs, i), span[2]) - Max(End(runs, i - 1), span[1]))
            IN [runs[i] EXCEPT !.count = overlap \div runs[i].width]]
    IN [source |-> ref, span |-> span, text |-> SelectSeq(slice, LAMBDA r : r.count > 0)]
=============================================================================
