let
    Source = Sorted, // Reference your main output table from PowerQuery-Optimized-CombinedIssues
    DuplicatesGrouped = Table.Group(
        Source,
        {"PrimaryIP", "Primary_StartInt", "Primary_EndInt", "ExportDate", "Server", "Connector"},
        {{"Count", each Table.RowCount(_), Int64.Type}, {"Rows", each _, type table}}
    ),
    DuplicatesOnly = Table.SelectRows(DuplicatesGrouped, each [Count] > 1)
in
    DuplicatesOnly
