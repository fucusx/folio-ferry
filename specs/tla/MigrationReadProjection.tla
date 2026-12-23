----------------------- MODULE MigrationReadProjection ------------------------
EXTENDS Naturals, Sequences, TLC

Positions(s) == 1..Len(s)
Min(a, b) == IF a < b THEN a ELSE b

ManagePermission(target) == IF target = "deployment" THEN "config.manage" ELSE "kb.manage"
CanObserve(grants, actor, target) == <<actor, ManagePermission(target), target>> \in grants

\* The retention floor is the last position before the first retained event,
\* not the first retained event itself. Retention never rewrites sequence IDs.
EventWindow(log, terminal, floor, after, limit) ==
    LET latest == Len(log)
        reset == after < floor \/ after > latest
        next == IF reset THEN after ELSE Min(latest, after + limit)
    IN [items |-> IF reset THEN <<>> ELSE SubSeq(log, after + 1, next),
        latestSeq |-> latest, nextAfterSeq |-> next, resetRequired |-> reset, terminal |-> terminal]

Unresolved(row) == row.state \in {"open", "inflight"}
FailureItem(row, no, canExpose) ==
    LET safe == [failureNo |-> no, mode |-> row.mode, status |-> row.state]
    IN IF canExpose THEN safe @@ [itemRef |-> row.item] ELSE safe

\* Position is a stable failure number, not an offset in a filtered sequence.
\* The caller supplies the immutable scan high water and a current ref proof.
FailureWindow(rows, after, limit, high, unresolvedOnly, canExpose(_)) ==
    LET ids == SelectSeq([n \in Positions(rows) |-> n],
                         LAMBDA n : after < n /\ n <= high /\ (~unresolvedOnly \/ Unresolved(rows[n])))
        page == SubSeq(ids, 1, Min(limit, Len(ids)))
    IN [items |-> [i \in Positions(page) |-> FailureItem(rows[page[i]], page[i], canExpose(rows[page[i]]))],
        highWater |-> high, hasMore |-> Len(page) < Len(ids),
        nextAfterNo |-> IF Len(page) = 0 THEN after ELSE page[Len(page)]]
=============================================================================
