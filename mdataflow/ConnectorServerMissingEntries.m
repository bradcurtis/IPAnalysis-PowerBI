// =============================================
// File: ConnectorServerMissingEntries.m
// Purpose: Finds entries present in one connector/server but missing in another, for comparison.
// Date: 2026-01-09
// Description:
//   - Keeps only latest ExportDate for each Connector/Server
//   - Adds IPKey for fast comparison
//   - Creates all possible connector/server pairs (excluding same server)
//   - Finds missing entries using anti-join
// =============================================

let
    Source = AllNormalizedIPs,
    // Step 1: Only keep the latest ExportDate for each Connector/Server
    WithRank = Table.AddColumn(
        Source,
        "Rank",
        each Table.RowCount(
            Table.SelectRows(
                Source,
                (r) => r[Connector] = [Connector] and r[Server] = [Server] and r[ExportDate] > [ExportDate]
            )
        ) + 1
    ),
    LatestOnly = Table.SelectRows(WithRank, each [Rank] = 1),
    Latest = Table.RemoveColumns(LatestOnly, {"Rank"}),

    // Step 2: Add a key for fast comparison
    WithKey = Table.AddColumn(Latest, "IPKey", each [IP] & "|" & Text.From([StartInt]) & "|" & Text.From([EndInt]), type text),

    // Step 3: Get all unique connector/server combos
    Combos = Table.Distinct(Table.SelectColumns(WithKey, {"Connector", "Server"})),

    // Step 4: Create all possible pairs (excluding same server)
    ComboPairs = Table.AddColumn(
        Combos,
        "OtherCombos",
        (row) => Table.SelectRows(Combos, (r) => r[Server] <> row[Server])
    ),
    ExpandedPairs = Table.ExpandTableColumn(ComboPairs, "OtherCombos", {"Connector", "Server"}, {"OtherConnector", "OtherServer"}),

    // Step 5: For each pair, find entries in the first combo missing from the second using anti-join
    CompareMissing = Table.AddColumn(
        ExpandedPairs,
        "MissingEntries",
        (pair) =>
            let
                thisComboRows = Table.SelectRows(WithKey, each [Connector] = pair[Connector] and [Server] = pair[Server]),
                otherComboRows = Table.SelectRows(WithKey, each [Connector] = pair[OtherConnector] and [Server] = pair[OtherServer]),
                missingRows = Table.SelectRows(thisComboRows, (row) =>
                    not List.Contains(otherComboRows[IPKey], row[IPKey])
                )
            in
                missingRows
    ),

    // Expand the missing entries for reporting
    Final = Table.ExpandTableColumn(
        CompareMissing,
        "MissingEntries",
        {"IP", "StartInt", "EndInt", "ExportDate", "SourceFile", "SourceFileName", "LineNumber"},
        {"MissingIP", "MissingStartInt", "MissingEndInt", "MissingExportDate", "MissingSourceFile", "MissingSourceFileName", "MissingLineNumber"}
    )
in
    Final