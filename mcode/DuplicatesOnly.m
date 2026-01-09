// =============================================
// File: DuplicatesOnly.m
// Purpose: Identifies duplicate entries in the main output table from PowerQuery-Optimized-CombinedIssues.
// Date: 2026-01-09
// Description:
//   - Groups by primary IP and related columns
//   - Counts occurrences
//   - Selects only groups with duplicates
// =============================================

let
    // Reference your main output table from PowerQuery-Optimized-CombinedIssues
    Source = Sorted, 
    
    // Grouping the source table by specified columns and aggregating the count and rows
    DuplicatesGrouped = Table.Group(
        Source,
        {"PrimaryIP", "Primary_StartInt", "Primary_EndInt", "ExportDate", "Server", "Connector"},
        {{"Count", each Table.RowCount(_), Int64.Type}, {"Rows", each _, type table}}
    ),
    
    // Selecting only the rows where the count of occurrences is greater than 1, indicating duplicates
    DuplicatesOnly = Table.SelectRows(DuplicatesGrouped, each [Count] > 1)
in
    // Outputting the table with duplicates
    DuplicatesOnly
