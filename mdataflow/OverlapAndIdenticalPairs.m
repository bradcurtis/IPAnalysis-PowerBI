// =============================================
// File: OverlapAndIdenticalPairs.m
// Purpose: Detects overlapping IP ranges and identical matches across connectors in AllNormalizedIPs.
// Date: 2026-01-09
// Description:
//   - Groups IPs by ExportDate and Server
//   - Uses sweep-line algorithm for overlap detection
//   - Identifies identical IP ranges across connectors
//   - Combines results and formats output
// =============================================

let
    Source = AllNormalizedIPs,
    // --- OVERLAP DETECTION (SWEEP LINE) ---
    Grouped = Table.Group(Source, {"ExportDate", "Server"}, {{"Rows", each _, type table}}),
    WithOverlaps = Table.AddColumn(Grouped, "Overlaps", each let
        tbl = [Rows],
        sorted = Table.Sort(tbl, {{"StartInt", Order.Ascending}, {"EndInt", Order.Ascending}}),
        rows = Table.ToRecords(sorted),
        seed = [Active = {}, Pairs = {}],
        folded = List.Accumulate(rows, seed, (state, current) =>
            let active = List.Select(state[Active], each _[EndInt] >= current[StartInt]),
                newPairs = List.Transform(active, (a) => [Primary = a, Secondary = current]),
                newActive = List.Combine({active, {current}}),
                newPairsList = List.Combine({state[Pairs], newPairs})
            in [Active = newActive, Pairs = newPairsList]),
        pairs = folded[Pairs]
    in pairs),

    // --- IDENTICALS ACROSS CONNECTORS ---
    IdenticalGroups = Table.Group(Source, {"ExportDate", "Server", "StartInt", "EndInt"}, {{"Rows", each _, type table}}),
    IdenticalPairs = List.Combine(
        List.Transform(IdenticalGroups[Rows], (tbl) =>
            let recs = Table.ToRecords(tbl) in
                if List.Count(recs) > 1 then
                    let
                        pairs = List.Transform(recs, (r1) => List.Transform(recs, (r2) => if r1[Connector] <> r2[Connector] then [Primary = r1, Secondary = r2] else null)),
                        flatPairs = List.RemoveNulls(List.Combine(pairs)),
                        deduped = List.Select(flatPairs, (p) => p[Primary][Connector] < p[Secondary][Connector])
                    in deduped
                else {}
        )
    ),

    // --- COMBINE RESULTS ---
    OverlapPairs = List.Combine(WithOverlaps[Overlaps]),
    AllPairs = List.Combine({OverlapPairs, IdenticalPairs}),
    CleanPairs = List.Select(AllPairs, each _ <> null and Value.Is(_, type record)),
    TablePairs = Table.FromRecords(CleanPairs),
    FilteredPairs = Table.SelectRows(TablePairs, each [Primary] <> null and [Secondary] <> null),
    ExpandPrimary = Table.ExpandRecordColumn(FilteredPairs, "Primary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"PrimaryIP","Primary_StartInt","Primary_EndInt","Primary_ExportDate","Primary_Server","Primary_Connector","Primary_SourceFile","Primary_SourceFileName","Primary_LineNumber"}),
    ExpandSecondary = Table.ExpandRecordColumn(ExpandPrimary, "Secondary", {"IP","StartInt","EndInt","ExportDate","Server","Connector","SourceFile","SourceFileName","LineNumber"}, {"SecondaryIP","Secondary_StartInt","Secondary_EndInt","Secondary_ExportDate","Secondary_Server","Secondary_Connector","Secondary_SourceFile","Secondary_SourceFileName","Secondary_LineNumber"}),

    // Relation: Only "Identical" or "Overlap"
    WithRelation = Table.AddColumn(
        ExpandSecondary,
        "Relation",
        each if [Primary_StartInt] = [Secondary_StartInt] and [Primary_EndInt] = [Secondary_EndInt] and [Primary_Connector] <> [Secondary_Connector]
            then "Identical"
            else "Overlap",
        type text
    ),

    AddSorted = Table.AddColumn(
        WithRelation,
        "SortedFields",
        each [
            SortedIP = List.Sort({[PrimaryIP], [SecondaryIP]}),
            SortedConnector = List.Sort({[Primary_Connector], [Secondary_Connector]}),
            SortedServer = List.Sort({[Primary_Server], [Secondary_Server]}),
            ExportDate = [Primary_ExportDate]
        ]
    ),
    ExpandSorted = Table.ExpandRecordColumn(AddSorted, "SortedFields", {"SortedIP", "SortedConnector", "SortedServer", "ExportDate"}, {"SortedIP", "SortedConnector", "SortedServer", "SortedExportDate"}),
    DedupedPairs = Table.Group(
        ExpandSorted,
        {"SortedIP", "SortedConnector", "SortedServer", "SortedExportDate"},
        {{"Row", each Table.FirstN(_,1){0}, type record}}
    ),
    DedupedPairsExpanded = Table.ExpandRecordColumn(DedupedPairs, "Row", Table.ColumnNames(WithRelation)),
    AddLinks = Table.AddColumn(
        DedupedPairsExpanded,
        "PrimaryIP_Link",
        each
            let
              fileUrl = Text.Replace([Primary_SourceFile] & [Primary_SourceFileName], " ", "%20"),
              fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
            in
          fileUrlEscaped
    ),
    AddLinks2 = Table.AddColumn(
        AddLinks,
        "SecondaryIP_Link",
        each
            let
              fileUrl = Text.Replace([Secondary_SourceFile] & [Secondary_SourceFileName], " ", "%20"),
              fileUrlEscaped = Text.Replace(fileUrl, "\\", "\\\\")
            in
              fileUrlEscaped
    )
in
    AddLinks2