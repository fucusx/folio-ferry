----------------------------- MODULE ReadPaging -------------------------------
EXTENDS Naturals, Sequences

\* Callers authorize and sort before paging. "after" is an offset in that
\* bound snapshot; sizes are incremental encoded sizes after envelope reserve.
RECURSIVE FittingCount(_, _, _, _)
FittingCount(sizes, after, limit, budget) ==
    IF limit = 0 \/ after = Len(sizes) THEN 0
    ELSE LET size == sizes[after + 1] IN
         IF size > budget THEN 0
         ELSE 1 + FittingCount(sizes, after + 1, limit - 1, budget - size)

PageSlice(visibleRows, sizes, after, limit, budget) ==
    LET count == FittingCount(sizes, after, limit, budget)
        stop == after + count
        oversized == IF after = Len(sizes) THEN FALSE ELSE sizes[after + 1] > budget
    IN [items |-> SubSeq(visibleRows, after + 1, stop), nextAfter |-> stop,
        more |-> stop < Len(visibleRows) /\ ~oversized, oversized |-> oversized]

PageCursor(binding, after, expiresAt) ==
    [binding |-> binding, after |-> after, expiresAt |-> expiresAt]

PageCursorValid(cursor, binding, now) ==
    cursor.binding = binding /\ now < cursor.expiresAt
=============================================================================
